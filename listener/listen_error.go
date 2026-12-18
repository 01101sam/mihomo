package listener

import (
	"fmt"
	"os"

	"github.com/metacubex/mihomo/log"
)

// ExitOnListenErrorEnv 设为 1 时，任何监听器绑定失败都让进程以非 0 退出；不设时只记日志（上游行为）
const ExitOnListenErrorEnv = "AP_EXIT_ON_LISTEN_ERROR"

func listenError(format string, args ...any) {
	log.Errorln(format, args...)
	if os.Getenv(ExitOnListenErrorEnv) == "1" {
		// 日志级别可能是 silent，所以原始错误另写一份到 stderr
		_, _ = fmt.Fprintf(os.Stderr, format+"\n", args...)
		os.Exit(1)
	}
}
