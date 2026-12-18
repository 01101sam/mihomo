package http_test

import (
	"bufio"
	"encoding/base64"
	"net"
	stdhttp "net/http"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/component/auth"
	authStore "github.com/metacubex/mihomo/listener/auth"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/listener/http"
	"github.com/metacubex/mihomo/tunnel"

	"github.com/stretchr/testify/require"
)

func TestAuthFailureIs407(t *testing.T) {
	upstream := startUpstreamProxy(t, 0)
	setupTunnel(t, upstream)

	store := authStore.NewAuthStore(auth.NewAuthenticator([]auth.AuthUser{{User: "user", Pass: "pass"}}))
	l, err := http.NewWithConfig(LC.AuthServer{Enable: true, Listen: "127.0.0.1:0", AuthStore: store}, inbound.NewListenConfig(), tunnel.Tunnel, inbound.WithInName("auth-test"))
	require.NoError(t, err)
	t.Cleanup(func() { _ = l.Close() })

	basic := func(credential string) string {
		return "Basic " + base64.StdEncoding.EncodeToString([]byte(credential))
	}
	cases := []struct {
		name          string
		authorization string
		status        int
	}{
		{"missing", "", stdhttp.StatusProxyAuthRequired},
		{"wrong password", basic("user:nope"), stdhttp.StatusProxyAuthRequired},
		{"unknown user", basic("ghost:pass"), stdhttp.StatusProxyAuthRequired},
		{"malformed", "Basic !!!", stdhttp.StatusProxyAuthRequired},
		{"valid", basic("user:pass"), stdhttp.StatusOK},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, err := net.Dial("tcp", l.Address())
			require.NoError(t, err)
			defer c.Close()
			_ = c.SetDeadline(time.Now().Add(5 * time.Second))
			req := "CONNECT ok.test:443 HTTP/1.1\r\nHost: ok.test:443\r\n"
			if tc.authorization != "" {
				req += "Proxy-Authorization: " + tc.authorization + "\r\n"
			}
			_, err = c.Write([]byte(req + "\r\n"))
			require.NoError(t, err)
			resp, err := stdhttp.ReadResponse(bufio.NewReader(c), nil)
			require.NoError(t, err)
			require.Equal(t, tc.status, resp.StatusCode)
			if tc.status == stdhttp.StatusProxyAuthRequired {
				require.Equal(t, "Basic", resp.Header.Get("Proxy-Authenticate"))
			}
		})
	}
}
