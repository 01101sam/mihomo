package listener

import (
	"fmt"
	"os"
	"sync/atomic"

	"github.com/metacubex/mihomo/log"
)

// ExitOnListenErrorEnv 设为 1 时，启动时监听器（mixed-port 等入站端口和 listeners[]）绑定失败让进程以非 0 退出；
// 不设时只记日志（上游行为）。只在第一次应用配置时生效：热重载时退出会断开所有连接，
// 而且新旧监听器交接时进程自己占着端口也会被当成冲突，所以重载时只记日志，由调用方检查端口。
const ExitOnListenErrorEnv = "AP_EXIT_ON_LISTEN_ERROR"

var started atomic.Bool

// MarkStarted 在第一次应用配置之后调用，之后的监听失败只记日志
func MarkStarted() {
	started.Store(true)
}

func listenError(format string, args ...any) {
	log.Errorln(format, args...)
	if os.Getenv(ExitOnListenErrorEnv) == "1" && !started.Load() {
		// 日志级别可能是 silent，所以原始错误另写一份到 stderr
		_, _ = fmt.Fprintf(os.Stderr, format+"\n", args...)
		os.Exit(1)
	}
}
