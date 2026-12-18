package ap

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"time"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

func fetchMain(args []string, _ io.Reader, stdout, stderr io.Writer) int {
	fs := newFlagSet("fetch", stderr)
	dir := fs.String("d", "", "configuration directory")
	file := fs.String("f", "", "configuration file")
	name := fs.String("p", "", "proxy or proxy group to fetch through")
	timeout := fs.Duration("timeout", 15*time.Second, "timeout of the whole fetch")
	positional, err := parseFlags(fs, args)
	if err != nil {
		return exitUsage
	}
	if len(positional) != 1 || *name == "" {
		_, _ = fmt.Fprintln(stderr, "usage: mihomo ap fetch -d <dir> -f <config> -p <proxy|group> [--timeout 15s] <url>")
		return exitUsage
	}

	ctx, cancel := context.WithTimeout(context.Background(), *timeout)
	defer cancel()
	if err := fetch(ctx, *dir, *file, *name, positional[0], stdout, stderr); err != nil {
		_, _ = fmt.Fprintln(stderr, err)
		return exitFailure
	}
	return 0
}

func fetch(ctx context.Context, dir, file, name, url string, stdout, stderr io.Writer) error {
	raw, err := loadRawConfig(dir, file)
	if err != nil {
		return fmt.Errorf("load config: %w", err)
	}
	proxy, err := loadProxy(raw, name)
	if err != nil {
		return err
	}

	client := &http.Client{Transport: &http.Transport{
		Proxy:             nil,
		ForceAttemptHTTP2: true,
		DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			metadata := &C.Metadata{NetWork: C.TCP}
			if err := metadata.SetRemoteAddress(address); err != nil {
				return nil, err
			}
			return proxy.DialContext(ctx, metadata)
		},
	}}
	defer client.CloseIdleConnections()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	response, err := client.Do(request)
	if err != nil {
		return fmt.Errorf("fetch %s via %s: %w", url, name, err)
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode > 299 {
		// 和 sing-box tools fetch 一样不按状态码判失败，只提示一下
		_, _ = fmt.Fprintf(stderr, "HTTP %s\n", response.Status)
	}
	if _, err := io.Copy(stdout, response.Body); err != nil {
		return fmt.Errorf("read body of %s via %s: %w", url, name, err)
	}
	return nil
}

// loadProxy 只解析 proxies、proxy-providers、proxy-groups，初始化 provider（file 型读本地文件），
// 关闭 provider 的健康检查，返回名为 name 的代理或代理组
func loadProxy(raw *config.RawConfig, name string) (C.Proxy, error) {
	trimmed := config.DefaultRawConfig()
	trimmed.Proxy = raw.Proxy
	trimmed.ProxyGroup = raw.ProxyGroup
	trimmed.ProxyProvider = withoutHealthCheck(raw.ProxyProvider)
	cfg, err := config.ParseRawConfig(trimmed)
	if err != nil {
		return nil, fmt.Errorf("parse config: %w", err)
	}

	var errs []error
	for providerName, pd := range cfg.Providers {
		if pd.VehicleType() == P.Compatible {
			continue
		}
		if err := pd.Initial(); err != nil {
			errs = append(errs, fmt.Errorf("proxy provider %s: %w", providerName, err))
		}
	}
	if len(errs) > 0 {
		return nil, errors.Join(errs...)
	}
	// dialer-proxy 按名字在 tunnel 里找前置代理，不登记的话带跳板的节点会报 proxyName not found
	tunnel.UpdateProxies(cfg.Proxies, cfg.Providers)
	if proxy, ok := cfg.Proxies[name]; ok {
		return proxy, nil
	}
	for _, pd := range cfg.Providers {
		for _, proxy := range pd.Proxies() {
			if proxy.Name() == name {
				return proxy, nil
			}
		}
	}
	return nil, fmt.Errorf("proxy or group %q not found", name)
}

func withoutHealthCheck(providers map[string]map[string]any) map[string]map[string]any {
	out := make(map[string]map[string]any, len(providers))
	for name, mapping := range providers {
		copied := make(map[string]any, len(mapping))
		for k, v := range mapping {
			if k != "health-check" {
				copied[k] = v
			}
		}
		out[name] = copied
	}
	return out
}
