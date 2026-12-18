package ap

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/stretchr/testify/require"
)

// startConnectProxy 起一个最小的 HTTP CONNECT 代理，记录经过它的请求数
func startConnectProxy(t *testing.T) (int, *atomic.Int32) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	t.Cleanup(func() { _ = l.Close() })
	var hits atomic.Int32
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				r := bufio.NewReader(c)
				request, err := http.ReadRequest(r)
				if err != nil || request.Method != http.MethodConnect {
					return
				}
				hits.Add(1)
				target, err := net.Dial("tcp", request.Host)
				if err != nil {
					_, _ = c.Write([]byte("HTTP/1.1 502 Bad Gateway\r\n\r\n"))
					return
				}
				defer target.Close()
				_, _ = c.Write([]byte("HTTP/1.1 200 Connection established\r\n\r\n"))
				go func() { _, _ = io.Copy(target, r) }()
				_, _ = io.Copy(c, target)
			}(c)
		}
	}()
	return l.Addr().(*net.TCPAddr).Port, &hits
}

func TestFetch(t *testing.T) {
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = fmt.Fprint(w, "ip=1.2.3.4\n")
	}))
	defer origin.Close()
	port, hits := startConnectProxy(t)
	dead := closedPort(t)

	dir := writeFiles(t, map[string]string{
		"config.yaml": `
proxies:
  - {name: dead, type: http, server: 127.0.0.1, port: ` + fmt.Sprint(dead) + `}
proxy-providers:
  pv:
    type: file
    path: ./providers/pv.yaml
    health-check: {enable: true, url: "http://127.0.0.1:1/never", interval: 300}
proxy-groups:
  - {name: G, type: select, use: [pv]}
`,
		"providers/pv.yaml": `
proxies:
  - {name: node, type: http, server: 127.0.0.1, port: ` + fmt.Sprint(port) + `}
`,
	})
	config := filepath.Join(dir, "config.yaml")

	t.Run("provider node", func(t *testing.T) {
		before := hits.Load()
		r := runAP(t, "", "fetch", "-d", dir, "-f", config, "-p", "node", origin.URL)
		require.Equal(t, 0, r.code, r.stderr)
		require.Equal(t, "ip=1.2.3.4\n", r.stdout)
		require.Equal(t, before+1, hits.Load())
	})
	t.Run("group, url before flags", func(t *testing.T) {
		r := runAP(t, "", "fetch", origin.URL, "-d", dir, "-f", config, "-p", "G", "--timeout", "5s")
		require.Equal(t, 0, r.code, r.stderr)
		require.Equal(t, "ip=1.2.3.4\n", r.stdout)
	})
	t.Run("dial failure", func(t *testing.T) {
		r := runAP(t, "", "fetch", "-d", dir, "-f", config, "-p", "dead", "--timeout", "2s", origin.URL)
		require.Equal(t, exitFailure, r.code)
		require.Empty(t, r.stdout)
		require.Contains(t, r.stderr, "via dead")
	})
	t.Run("unknown proxy", func(t *testing.T) {
		r := runAP(t, "", "fetch", "-d", dir, "-f", config, "-p", "ghost", origin.URL)
		require.Equal(t, exitFailure, r.code)
		require.Contains(t, r.stderr, `"ghost" not found`)
	})
	t.Run("broken provider file", func(t *testing.T) {
		broken := writeFiles(t, map[string]string{
			"config.yaml": "proxy-providers:\n  pv: {type: file, path: ./pv.yaml}\n",
			"pv.yaml":     "proxies:\n  - {name: bad, type: nope}\n",
		})
		r := runAP(t, "", "fetch", "-d", broken, "-f", filepath.Join(broken, "config.yaml"), "-p", "DIRECT", origin.URL)
		require.Equal(t, exitFailure, r.code)
		require.Contains(t, r.stderr, "proxy provider pv")
	})
	t.Run("missing url", func(t *testing.T) {
		r := runAP(t, "", "fetch", "-d", dir, "-p", "node")
		require.Equal(t, exitUsage, r.code)
		require.True(t, strings.Contains(r.stderr, "usage"))
	})
}

func closedPort(t *testing.T) int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	port := l.Addr().(*net.TCPAddr).Port
	require.NoError(t, l.Close())
	return port
}
