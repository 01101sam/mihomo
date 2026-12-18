package ap

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"strings"

	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/rules"
	RP "github.com/metacubex/mihomo/rules/provider"
)

// matcher 判断一条连接元数据是否命中，与路由时的规则匹配逻辑相同
type matcher func(metadata *C.Metadata) bool

// noLookupHelper 不做 DNS 解析、不查进程：IP 类规则只对 IP 形式的主机生效
var noLookupHelper = C.RuleMatchHelper{
	ResolveIP:     func() {},
	FindProcess:   func() {},
	CheckPassRule: func(string) bool { return false },
}

func matchMain(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	fs := newFlagSet("match", stderr)
	regex := fs.String("regex", "", "DOMAIN-REGEX pattern")
	providerPath := fs.String("rule-provider", "", "rule provider file")
	behavior := fs.String("behavior", "", "rule provider behavior: domain, ipcidr or classical")
	format := fs.String("format", "yaml", "rule provider format: text, yaml or mrs")
	hosts, err := parseFlags(fs, args)
	if err != nil {
		return exitUsage
	}
	if (*regex == "") == (*providerPath == "") {
		_, _ = fmt.Fprintln(stderr, "usage: mihomo ap match (--regex <pattern> | --rule-provider <path> --behavior <behavior> [--format <format>]) [host...]")
		return exitUsage
	}

	var match matcher
	if *regex != "" {
		match, err = regexMatcher(*regex)
	} else {
		match, err = ruleProviderMatcher(*providerPath, *behavior, *format)
	}
	if err != nil {
		_, _ = fmt.Fprintln(stderr, err)
		return exitUsage
	}

	encoder := json.NewEncoder(stdout)
	emit := func(host string) error {
		metadata, err := hostMetadata(host)
		if err != nil {
			return err
		}
		return encoder.Encode(struct {
			Host    string `json:"host"`
			Matched bool   `json:"matched"`
		}{host, match(metadata)})
	}
	if len(hosts) == 0 {
		scanner := bufio.NewScanner(stdin)
		for scanner.Scan() {
			if host := strings.TrimSpace(scanner.Text()); host != "" {
				hosts = append(hosts, host)
			}
		}
		if err := scanner.Err(); err != nil {
			_, _ = fmt.Fprintln(stderr, err)
			return exitFailure
		}
	}
	for _, host := range hosts {
		if err := emit(host); err != nil {
			_, _ = fmt.Fprintln(stderr, err)
			return exitUsage
		}
	}
	return 0
}

func regexMatcher(pattern string) (matcher, error) {
	rule, err := rules.ParseRule("DOMAIN-REGEX", pattern, "", nil, nil)
	if err != nil {
		return nil, fmt.Errorf("invalid DOMAIN-REGEX %q: %w", pattern, err)
	}
	return func(metadata *C.Metadata) bool {
		matched, _ := rule.Match(metadata, noLookupHelper)
		return matched
	}, nil
}

func ruleProviderMatcher(path, behavior, format string) (matcher, error) {
	parsedBehavior, err := P.ParseBehavior(behavior)
	if err != nil {
		return nil, err
	}
	parsedFormat, err := P.ParseRuleFormat(format)
	if err != nil {
		return nil, err
	}
	buf, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	ruleSet, errs := RP.ParseRuleSetStrict(buf, parsedBehavior, parsedFormat, rules.ParseRule)
	if len(errs) > 0 {
		return nil, joinLines(path, errs)
	}
	return func(metadata *C.Metadata) bool {
		return ruleSet.Match(metadata, noLookupHelper)
	}, nil
}

// hostMetadata 把主机（可带端口）变成路由用的连接元数据；不带端口时端口为 0
func hostMetadata(host string) (*C.Metadata, error) {
	address := host
	if _, _, err := net.SplitHostPort(host); err != nil {
		address = net.JoinHostPort(strings.Trim(host, "[]"), "0")
	}
	metadata := &C.Metadata{NetWork: C.TCP}
	if err := metadata.SetRemoteAddress(address); err != nil {
		return nil, fmt.Errorf("invalid host %q: %w", host, err)
	}
	return metadata, nil
}

// joinLines 把多条错误合成一个错误，每条一行并带上来源
func joinLines(source string, errs []error) error {
	lines := make([]string, len(errs))
	for i, err := range errs {
		lines[i] = source + ": " + err.Error()
	}
	return fmt.Errorf("%s", strings.Join(lines, "\n"))
}
