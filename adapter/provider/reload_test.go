package provider

import (
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel/statistic"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// fakeVehicle 是内容可以随时改的远程来源。path 指向不存在的文件时，Initial 直接从它读。
type fakeVehicle struct {
	mu      sync.Mutex
	path    string
	content []byte
	err     error
}

func (v *fakeVehicle) set(content string, err error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.content, v.err = []byte(content), err
}

func (v *fakeVehicle) Read(ctx context.Context, old utils.HashType) ([]byte, utils.HashType, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.err != nil {
		return nil, utils.HashType{}, v.err
	}
	hash := utils.MakeHash(v.content)
	if old.Equal(hash) {
		return nil, old, nil
	}
	return v.content, hash, nil
}
func (v *fakeVehicle) Write([]byte) error  { return nil }
func (v *fakeVehicle) Path() string        { return v.path }
func (v *fakeVehicle) Url() string         { return "http://provider.test" }
func (v *fakeVehicle) Proxy() string       { return "" }
func (v *fakeVehicle) Type() P.VehicleType { return P.HTTP }

func newVehicle(t *testing.T, content string) *fakeVehicle {
	v := &fakeVehicle{path: filepath.Join(t.TempDir(), "absent.yaml")}
	v.set(content, nil)
	return v
}

type fakeAdapter struct {
	C.ProxyAdapter
	provider string
}

func (a fakeAdapter) Name() string           { return "node" }
func (a fakeAdapter) Addr() string           { return "192.0.2.1:1" }
func (a fakeAdapter) ProxyInfo() C.ProxyInfo { return C.ProxyInfo{ProviderName: a.provider} }

// connect 登记一条经过 provider 的连接，返回一个函数，报告这条连接是否已被关闭。
func connect(t *testing.T, provider string) (closed func() bool) {
	local, remote := net.Pipe()
	t.Cleanup(func() { _ = local.Close(); _ = remote.Close() })
	statistic.NewTCPTracker(outbound.NewConn(local, fakeAdapter{provider: provider}), statistic.DefaultManager, &C.Metadata{}, nil, 0, 0, true)
	return func() bool {
		_ = remote.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
		_, err := remote.Read(make([]byte, 1))
		var netErr net.Error
		return !(errors.As(err, &netErr) && netErr.Timeout())
	}
}

// load 模拟一次配置重载里的这个 provider：用 config 新建，再 Initial。
func load(t *testing.T, name string, v *fakeVehicle, config string) (*ProxySetProvider, error) {
	t.Helper()
	hc := NewHealthCheck([]C.Proxy{}, "", 0, 0, true, nil)
	parser := func([]byte) ([]C.Proxy, error) { return []C.Proxy{}, nil }
	pp, err := NewProxySetProvider(name, 0, nil, parser, v, hc, utils.MakeHash([]byte(config)))
	require.NoError(t, err)
	t.Cleanup(func() { _ = pp.Close() })
	return pp, pp.Initial()
}

func mustLoad(t *testing.T, name string, v *fakeVehicle, config string) *ProxySetProvider {
	t.Helper()
	pp, err := load(t, name, v, config)
	require.NoError(t, err)
	return pp
}

func resetInitialStates() {
	initialStates.Lock()
	defer initialStates.Unlock()
	initialStates.byName = map[string]*trackedState{}
}

func TestReloadKeepsConnectionsOfAnUnchangedProvider(t *testing.T) {
	resetInitialStates()
	v := newVehicle(t, "v1")
	mustLoad(t, "a", v, "cfg")
	closed := connect(t, "a")
	mustLoad(t, "a", v, "cfg")
	assert.False(t, closed())
}

func TestReloadClosesConnectionsWhenTheContentChanged(t *testing.T) {
	resetInitialStates()
	v := newVehicle(t, "v1")
	mustLoad(t, "a", v, "cfg")
	closed := connect(t, "a")
	v.set("v2", nil)
	mustLoad(t, "a", v, "cfg")
	assert.True(t, closed())
}

func TestReloadClosesConnectionsWhenTheProviderConfigChanged(t *testing.T) {
	resetInitialStates()
	v := newVehicle(t, "v1")
	mustLoad(t, "a", v, "cfg")
	closed := connect(t, "a")
	mustLoad(t, "a", v, "cfg with another override")
	assert.True(t, closed())
}

func TestAnUpdateAppliedBeforeTheReloadIsNotAChange(t *testing.T) {
	resetInitialStates()
	v := newVehicle(t, "v1")
	running := mustLoad(t, "a", v, "cfg")
	v.set("v2", nil)
	require.NoError(t, running.Update())
	closed := connect(t, "a")
	mustLoad(t, "a", v, "cfg")
	assert.False(t, closed())
}

func TestAProviderThatFailedInitialAndRecoveredLaterIsTracked(t *testing.T) {
	resetInitialStates()
	v := newVehicle(t, "")
	v.set("", errors.New("network down"))
	running, err := load(t, "a", v, "cfg")
	require.Error(t, err)
	v.set("v1", nil)
	require.NoError(t, running.Update()) // 拉取循环后来成功了
	closed := connect(t, "a")
	mustLoad(t, "a", v, "cfg")
	assert.False(t, closed())
}

func TestAProviderThatFailedInitialOnAReloadAndRecoveredLaterIsTracked(t *testing.T) {
	resetInitialStates()
	v := newVehicle(t, "v1")
	mustLoad(t, "a", v, "cfg")
	v.set("", errors.New("flap"))
	running, err := load(t, "a", v, "cfg")
	require.Error(t, err)
	v.set("v2", nil)
	require.NoError(t, running.Update())
	closed := connect(t, "a")
	mustLoad(t, "a", v, "cfg")
	assert.False(t, closed())
}

func TestAnUpdateFromAReplacedProviderIsIgnored(t *testing.T) {
	resetInitialStates()
	oldSource, source := newVehicle(t, "v1"), newVehicle(t, "v1")
	replaced := mustLoad(t, "a", oldSource, "cfg")
	mustLoad(t, "a", source, "cfg")
	oldSource.set("stale", nil)
	require.NoError(t, replaced.Update()) // 旧 provider 的拉取在重载后才停
	closed := connect(t, "a")
	mustLoad(t, "a", source, "cfg")
	assert.False(t, closed())
}

func TestCloseRemovedProvidersClosesOnlyTheirConnections(t *testing.T) {
	resetInitialStates()
	kept := mustLoad(t, "kept", newVehicle(t, "v1"), "cfg")
	mustLoad(t, "gone", newVehicle(t, "v1"), "cfg")
	keptClosed, goneClosed := connect(t, "kept"), connect(t, "gone")
	CloseRemovedProviders(map[string]P.ProxyProvider{"kept": kept})
	assert.False(t, keptClosed())
	assert.True(t, goneClosed())
}

// 缓存文件比 interval 旧时，Fetcher.Initial 会在后台立即拉取，和 Initial 记状态并发。用 -race 跑。
func TestInitialRacingTheFirstPull(t *testing.T) {
	for i := 0; i < 50; i++ {
		resetInitialStates()
		path := filepath.Join(t.TempDir(), "cache.yaml")
		require.NoError(t, os.WriteFile(path, []byte("cached"), 0o644))
		old := time.Now().Add(-2 * time.Hour)
		require.NoError(t, os.Chtimes(path, old, old))
		v := &fakeVehicle{path: path}
		v.set("fresh", nil)
		hc := NewHealthCheck([]C.Proxy{}, "", 0, 0, true, nil)
		pp, err := NewProxySetProvider("a", time.Hour, nil, func([]byte) ([]C.Proxy, error) { return []C.Proxy{}, nil }, v, hc, utils.MakeHash([]byte("cfg")))
		require.NoError(t, err)
		require.NoError(t, pp.Initial())
		_ = pp.Close()
	}
}

func TestMappingHashIgnoresKeyOrder(t *testing.T) {
	a := map[string]any{"type": "file", "path": "./a.yaml", "override": map[string]any{"udp": true, "dialer-proxy": "x"}}
	b := map[string]any{"override": map[string]any{"dialer-proxy": "x", "udp": true}, "path": "./a.yaml", "type": "file"}
	assert.True(t, mappingHash(a).Equal(mappingHash(b)))
	b["path"] = "./b.yaml"
	assert.False(t, mappingHash(a).Equal(mappingHash(b)))
}
