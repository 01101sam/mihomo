package ap

import (
	"fmt"
	"net"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
)

func validFiles(busyPort int) map[string]string {
	return map[string]string{
		"config.yaml": fmt.Sprintf(`
mixed-port: %d
listeners:
  - {name: in, type: http, listen: 127.0.0.1, port: %d}
proxies:
  - {name: direct-2, type: direct}
proxy-providers:
  pv:
    type: file
    path: ./providers/pv.yaml
    health-check: {enable: true, url: "http://127.0.0.1:1/never", interval: 300}
  remote:
    type: http
    url: http://127.0.0.1:1/never.yaml
    path: ./providers/remote.yaml
proxy-groups:
  - {name: G, type: select, use: [pv], proxies: [direct-2]}
rule-providers:
  ads: {type: file, behavior: domain, format: text, path: ./rules/ads.txt}
  cls: {type: file, behavior: classical, path: ./rules/cls.yaml}
  inl: {type: inline, behavior: domain, payload: ["+.inline.test"]}
  remote-rules: {type: http, behavior: domain, url: http://127.0.0.1:1/never.txt, format: text}
rules:
  - RULE-SET,ads,REJECT
  - RULE-SET,cls,G
  - RULE-SET,inl,DIRECT
  - DOMAIN-REGEX,^foo\.,G
  - MATCH,G
`, busyPort, busyPort),
		"providers/pv.yaml": "proxies:\n  - {name: node, type: http, server: 127.0.0.1, port: 1}\n",
		"rules/ads.txt":     "# ads\n+.ads.test\nexact.test\n",
		"rules/cls.yaml":    "payload:\n  - DOMAIN-SUFFIX,cls.test\n  - IP-CIDR,10.0.0.0/8\n",
	}
}

func runCheck(t *testing.T, files map[string]string) result {
	dir := writeFiles(t, files)
	return runAP(t, "", "check", "-d", dir, "-f", filepath.Join(dir, "config.yaml"))
}

func TestCheck(t *testing.T) {
	// 端口被占用也能通过，说明 check 不监听
	busy, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	defer busy.Close()
	port := busy.Addr().(*net.TCPAddr).Port

	t.Run("valid", func(t *testing.T) {
		r := runCheck(t, validFiles(port))
		require.Equal(t, 0, r.code, r.stderr)
		require.Empty(t, r.stdout)
	})

	broken := func(edit func(files map[string]string)) result {
		files := validFiles(port)
		edit(files)
		return runCheck(t, files)
	}
	t.Run("bad lines in rule providers are listed one by one", func(t *testing.T) {
		r := broken(func(files map[string]string) {
			files["rules/ads.txt"] = "+.ads.test\nbad/one\nok.test\nbad/two\n"
			files["rules/cls.yaml"] = "payload:\n  - DOMAIN-SUFFIX,cls.test\n  - NOPE,x\n"
		})
		require.Equal(t, exitFailure, r.code)
		lines := strings.Split(strings.TrimSpace(r.stderr), "\n")
		require.Len(t, lines, 3, r.stderr)
		require.Contains(t, lines[0], "rule provider ads: ./rules/ads.txt: line 2:")
		require.Contains(t, lines[0], "bad/one")
		require.Contains(t, lines[1], "line 4:")
		require.Contains(t, lines[2], "rule provider cls: ./rules/cls.yaml: line 3:")
	})
	t.Run("bad inline payload", func(t *testing.T) {
		r := broken(func(files map[string]string) {
			files["config.yaml"] = strings.Replace(files["config.yaml"], `["+.inline.test"]`, `["+.inline.test", "a/b"]`, 1)
		})
		require.Equal(t, exitFailure, r.code)
		require.Contains(t, r.stderr, "rule provider inl: payload[1]")
	})
	t.Run("missing rule provider file", func(t *testing.T) {
		r := broken(func(files map[string]string) { delete(files, "rules/ads.txt") })
		require.Equal(t, exitFailure, r.code)
		require.Contains(t, r.stderr, "rule provider ads:")
	})
	t.Run("bad proxy in proxy provider", func(t *testing.T) {
		r := broken(func(files map[string]string) {
			files["providers/pv.yaml"] = "proxies:\n  - {name: bad, type: nope}\n"
		})
		require.Equal(t, exitFailure, r.code)
		require.Contains(t, r.stderr, "proxy provider pv:")
	})
	t.Run("invalid config", func(t *testing.T) {
		r := broken(func(files map[string]string) {
			files["config.yaml"] = strings.Replace(files["config.yaml"], "MATCH,G", "MATCH,MISSING", 1)
		})
		require.Equal(t, exitFailure, r.code)
		require.Contains(t, r.stderr, "parse config:")
	})
}
