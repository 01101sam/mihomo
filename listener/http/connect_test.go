package http_test

import (
	"bufio"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/adapter/outbound"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener/http"
	"github.com/metacubex/mihomo/listener/mixed"
	"github.com/metacubex/mihomo/rules"
	"github.com/metacubex/mihomo/tunnel"

	"github.com/stretchr/testify/require"
)

// upstreamProxy 是一个慢速的上游 HTTP 代理：收到 CONNECT 后等一会儿才回 200，并记录回复时刻
type upstreamProxy struct {
	listener  net.Listener
	repliedAt atomic.Int64
}

func startUpstreamProxy(t *testing.T, delay time.Duration) *upstreamProxy {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	t.Cleanup(func() { _ = l.Close() })
	u := &upstreamProxy{listener: l}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				r := bufio.NewReader(c)
				for {
					line, err := r.ReadString('\n')
					if err != nil {
						return
					}
					if line == "\r\n" {
						break
					}
				}
				time.Sleep(delay)
				u.repliedAt.Store(time.Now().UnixNano())
				_, _ = c.Write([]byte("HTTP/1.1 200 Connection established\r\n\r\n"))
				_, _ = c.Write([]byte("hello"))
				_, _ = r.ReadByte()
			}(c)
		}
	}()
	return u
}

func closedPort(t *testing.T) int {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	port := l.Addr().(*net.TCPAddr).Port
	require.NoError(t, l.Close())
	return port
}

func setupTunnel(t *testing.T, upstream *upstreamProxy) {
	port := upstream.listener.Addr().(*net.TCPAddr).Port
	up, err := outbound.NewHttp(outbound.HttpOption{Name: "up", Server: "127.0.0.1", Port: port})
	require.NoError(t, err)
	proxies := map[string]C.Proxy{
		"DIRECT":      adapter.NewProxy(outbound.NewDirect()),
		"REJECT":      adapter.NewProxy(outbound.NewReject()),
		"REJECT-DROP": adapter.NewProxy(outbound.NewRejectDrop()),
		"up":          adapter.NewProxy(up),
	}
	var rs []C.Rule
	for _, line := range []string{
		"DOMAIN,reject.test,REJECT",
		"DOMAIN,drop.test,REJECT-DROP",
		"DOMAIN,ok.test,up",
		"MATCH,DIRECT",
	} {
		parts := strings.Split(line, ",")
		payload := ""
		if len(parts) == 3 {
			payload = parts[1]
		}
		rule, err := rules.ParseRule(parts[0], payload, parts[len(parts)-1], nil, nil)
		require.NoError(t, err)
		rs = append(rs, rule)
	}
	tunnel.UpdateProxies(proxies, nil)
	tunnel.UpdateRules(rs, nil, nil)
	tunnel.OnRunning()
}

// connect 发一个 CONNECT，返回状态行和收到状态行的时刻
func connect(t *testing.T, proxyAddr, target string) (string, int64, *bufio.Reader, net.Conn) {
	c, err := net.Dial("tcp", proxyAddr)
	require.NoError(t, err)
	t.Cleanup(func() { _ = c.Close() })
	_ = c.SetDeadline(time.Now().Add(10 * time.Second))
	_, err = c.Write([]byte("CONNECT " + target + " HTTP/1.1\r\nHost: " + target + "\r\n\r\n"))
	require.NoError(t, err)
	r := bufio.NewReader(c)
	status, err := r.ReadString('\n')
	require.NoError(t, err)
	return strings.TrimSpace(status), time.Now().UnixNano(), r, c
}

func testConnect(t *testing.T, proxyAddr string, upstream *upstreamProxy) {
	t.Run("success after upstream established", func(t *testing.T) {
		upstream.repliedAt.Store(0)
		status, at, r, _ := connect(t, proxyAddr, "ok.test:443")
		require.Equal(t, "HTTP/1.1 200 Connection established", status)
		replied := upstream.repliedAt.Load()
		require.NotZero(t, replied, "200 arrived before the upstream finished its CONNECT")
		require.LessOrEqual(t, replied, at)
		blank, err := r.ReadString('\n')
		require.NoError(t, err)
		require.Equal(t, "\r\n", blank)
		body := make([]byte, 5)
		_, err = r.Read(body)
		require.NoError(t, err)
		require.Equal(t, "hello", string(body))
	})
	t.Run("dial failure is 502", func(t *testing.T) {
		status, _, _, _ := connect(t, proxyAddr, "127.0.0.1:"+strconv.Itoa(closedPort(t)))
		require.Equal(t, "HTTP/1.1 502 Bad Gateway", status)
	})
	t.Run("REJECT is 403", func(t *testing.T) {
		status, _, _, _ := connect(t, proxyAddr, "reject.test:443")
		require.Equal(t, "HTTP/1.1 403 Forbidden", status)
	})
	t.Run("REJECT-DROP is 403", func(t *testing.T) {
		status, _, _, _ := connect(t, proxyAddr, "drop.test:443")
		require.Equal(t, "HTTP/1.1 403 Forbidden", status)
	})
}

func TestConnectRespondsAfterDial(t *testing.T) {
	upstream := startUpstreamProxy(t, 300*time.Millisecond)
	setupTunnel(t, upstream)
	inbound.SetAllowedIPs([]netip.Prefix{netip.MustParsePrefix("0.0.0.0/0")})

	t.Run("http", func(t *testing.T) {
		l, err := http.NewWithAuthenticate("127.0.0.1:0", tunnel.Tunnel, false)
		require.NoError(t, err)
		t.Cleanup(func() { _ = l.Close() })
		testConnect(t, l.Address(), upstream)
	})
	t.Run("mixed", func(t *testing.T) {
		l, err := mixed.New("127.0.0.1:0", tunnel.Tunnel)
		require.NoError(t, err)
		t.Cleanup(func() { _ = l.Close() })
		testConnect(t, l.Address(), upstream)
	})
}
