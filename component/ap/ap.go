// Package ap 是 affordable-proxy 用到的 mihomo 子命令（mihomo ap ...）。
// 这些子命令只解析配置、读本地文件，不启动任何监听器。
package ap

import (
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	_ "github.com/metacubex/mihomo/hub/executor" // config.ParseRawConfig 经 linkname 用到 executor 里的 temporaryUpdateGeneral
	"github.com/metacubex/mihomo/log"

	"github.com/sirupsen/logrus"
)

// 退出码：1 表示执行失败（网络、文件、配置内容），2 表示参数或输入不合法
const (
	exitFailure = 1
	exitUsage   = 2
)

type command struct {
	name  string
	usage string
	run   func(args []string, stdin io.Reader, stdout, stderr io.Writer) int
}

func commands() []command {
	return []command{
		{"fetch", "fetch -d <dir> -f <config> -p <proxy|group> [--timeout 15s] <url>", fetchMain},
		{"match", "match (--regex <pattern> | --rule-provider <path> --behavior <behavior> [--format <format>]) [host...]", matchMain},
		{"check", "check -d <dir> -f <config>", checkMain},
	}
}

// Run 是主程序里唯一的接入点：命令行是 mihomo ap ... 时运行子命令并以它的退出码结束进程，
// 其他情况直接返回。主程序只调用这一行，补丁对 main.go 的改动因此只有这一行和一个 import，
// 能同时应用到上游 Alpha 和各个正式标签。
func Run(args []string) {
	if len(args) > 1 && args[1] == "ap" {
		os.Exit(Main(args[2:]))
	}
}

// Main 运行 mihomo ap 子命令，返回进程退出码
func Main(args []string) int {
	return run(args, os.Stdin, os.Stdout, os.Stderr)
}

func run(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	// 子命令的 stdout 是结果，日志一律写 stderr
	logrus.SetOutput(stderr)
	log.SetLevel(log.WARNING)
	if len(args) > 0 {
		for _, cmd := range commands() {
			if cmd.name == args[0] {
				return cmd.run(args[1:], stdin, stdout, stderr)
			}
		}
	}
	_, _ = fmt.Fprintln(stderr, "usage: mihomo ap <command> [flags]")
	for _, cmd := range commands() {
		_, _ = fmt.Fprintln(stderr, "  mihomo ap "+cmd.usage)
	}
	return exitUsage
}

// parseFlags 允许参数和位置参数交错，返回位置参数
func parseFlags(fs *flag.FlagSet, args []string) ([]string, error) {
	var positional []string
	for {
		if err := fs.Parse(args); err != nil {
			return nil, err
		}
		args = fs.Args()
		if len(args) == 0 {
			return positional, nil
		}
		positional = append(positional, args[0])
		args = args[1:]
	}
}

func newFlagSet(name string, stderr io.Writer) *flag.FlagSet {
	fs := flag.NewFlagSet("mihomo ap "+name, flag.ContinueOnError)
	fs.SetOutput(stderr)
	return fs
}

// loadRawConfig 按 mihomo 主程序的 -d / -f 规则定位并读取配置；相对路径相对当前目录
func loadRawConfig(dir, file string) (*config.RawConfig, error) {
	if dir != "" {
		abs, err := filepath.Abs(dir)
		if err != nil {
			return nil, err
		}
		C.SetHomeDir(abs)
	}
	if file != "" {
		abs, err := filepath.Abs(file)
		if err != nil {
			return nil, err
		}
		C.SetConfig(abs)
	}
	buf, err := os.ReadFile(C.Path.Config())
	if err != nil {
		return nil, err
	}
	return config.UnmarshalRawConfig(buf)
}
