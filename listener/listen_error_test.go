package listener

import (
	"net"
	"os"
	"os/exec"
	"strconv"
	"testing"

	"github.com/metacubex/mihomo/tunnel"

	"github.com/stretchr/testify/require"
)

const (
	busyPortEnv = "AP_TEST_BUSY_PORT"
	startedEnv  = "AP_TEST_STARTED"
)

// TestListenErrorHelper 只在子进程里运行：在已被占用的端口上启动 mixed 监听器
func TestListenErrorHelper(t *testing.T) {
	port := os.Getenv(busyPortEnv)
	if port == "" {
		t.Skip("helper for TestExitOnListenError")
	}
	p, _ := strconv.Atoi(port)
	if os.Getenv(startedEnv) == "1" {
		MarkStarted() // 模拟热重载：第一次应用配置已经完成
	}
	ReCreateMixed(p, tunnel.Tunnel)
	os.Exit(0) // 没有退出说明监听失败被忽略了
}

func runHelper(t *testing.T, port int, exitOnError bool, extraEnv ...string) (int, string) {
	cmd := exec.Command(os.Args[0], "-test.run=^TestListenErrorHelper$")
	cmd.Env = append(append(os.Environ(), busyPortEnv+"="+strconv.Itoa(port)), extraEnv...)
	if exitOnError {
		cmd.Env = append(cmd.Env, ExitOnListenErrorEnv+"=1")
	}
	out, _ := cmd.CombinedOutput()
	return cmd.ProcessState.ExitCode(), string(out)
}

func TestExitOnListenError(t *testing.T) {
	SetBindAddress("127.0.0.1")
	busy, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	defer busy.Close()
	port := busy.Addr().(*net.TCPAddr).Port

	code, out := runHelper(t, port, true)
	require.Equal(t, 1, code, out)
	require.Contains(t, out, "address already in use")

	code, out = runHelper(t, port, false)
	require.Equal(t, 0, code, out)

	code, out = runHelper(t, port, true, startedEnv+"=1")
	require.Equal(t, 0, code, "a listen error after the first apply only logs: "+out)
}
