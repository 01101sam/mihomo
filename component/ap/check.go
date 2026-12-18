package ap

import (
	"fmt"
	"io"
	"os"
	"sort"

	"github.com/metacubex/mihomo/common/structure"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/rules"
	RP "github.com/metacubex/mihomo/rules/provider"
)

func checkMain(args []string, _ io.Reader, _, stderr io.Writer) int {
	fs := newFlagSet("check", stderr)
	dir := fs.String("d", "", "configuration directory")
	file := fs.String("f", "", "configuration file")
	positional, err := parseFlags(fs, args)
	if err != nil {
		return exitUsage
	}
	if len(positional) != 0 {
		_, _ = fmt.Fprintln(stderr, "usage: mihomo ap check -d <dir> -f <config>")
		return exitUsage
	}
	errs := check(*dir, *file)
	for _, err := range errs {
		_, _ = fmt.Fprintln(stderr, err)
	}
	if len(errs) > 0 {
		return exitFailure
	}
	return 0
}

// check 解析配置，并从本地文件严格加载 file 型 proxy-provider 和 rule-provider（以及 inline 型 rule-provider）。
// 不联网、不监听：http 型 provider 跳过，provider 的健康检查被关掉。
func check(dir, file string) []error {
	raw, err := loadRawConfig(dir, file)
	if err != nil {
		return []error{fmt.Errorf("load config: %w", err)}
	}
	raw.ProxyProvider = withoutHealthCheck(raw.ProxyProvider)
	cfg, err := config.ParseRawConfig(raw)
	if err != nil {
		return []error{fmt.Errorf("parse config: %w", err)}
	}

	var errs []error
	for _, name := range sortedKeys(cfg.Providers) {
		pd := cfg.Providers[name]
		if pd.VehicleType() != P.File {
			continue
		}
		if err := pd.Initial(); err != nil {
			errs = append(errs, fmt.Errorf("proxy provider %s: %w", name, err))
		}
	}
	for _, name := range sortedKeys(raw.RuleProvider) {
		for _, err := range checkRuleProvider(raw.RuleProvider[name]) {
			errs = append(errs, fmt.Errorf("rule provider %s: %w", name, err))
		}
	}
	return errs
}

type ruleProviderSchema struct {
	Type     string   `provider:"type"`
	Behavior string   `provider:"behavior"`
	Path     string   `provider:"path,omitempty"`
	Format   string   `provider:"format,omitempty"`
	Payload  []string `provider:"payload,omitempty"`
}

func checkRuleProvider(mapping map[string]any) []error {
	schema := &ruleProviderSchema{}
	decoder := structure.NewDecoder(structure.Option{TagName: "provider", WeaklyTypedInput: true})
	if err := decoder.Decode(mapping, schema); err != nil {
		return []error{err}
	}
	behavior, err := P.ParseBehavior(schema.Behavior)
	if err != nil {
		return []error{err}
	}
	switch schema.Type {
	case "file":
		format, err := P.ParseRuleFormat(schema.Format)
		if err != nil {
			return []error{err}
		}
		path := C.Path.Resolve(schema.Path)
		buf, err := os.ReadFile(path)
		if err != nil {
			return []error{err}
		}
		_, errs := RP.ParseRuleSetStrict(buf, behavior, format, rules.ParseRule)
		return prefixErrors(schema.Path, errs)
	case "inline":
		_, errs := RP.ParseRulePayloadStrict(schema.Payload, behavior, rules.ParseRule)
		return errs
	default:
		return nil // http 型要联网，跳过
	}
}

func prefixErrors(prefix string, errs []error) []error {
	out := make([]error, len(errs))
	for i, err := range errs {
		out[i] = fmt.Errorf("%s: %w", prefix, err)
	}
	return out
}

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}
