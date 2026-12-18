package ap

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
)

type result struct {
	code   int
	stdout string
	stderr string
}

func runAP(t *testing.T, stdin string, args ...string) result {
	t.Helper()
	var stdout, stderr bytes.Buffer
	code := run(args, strings.NewReader(stdin), &stdout, &stderr)
	return result{code, stdout.String(), stderr.String()}
}

// writeFiles 在临时目录里写文件，返回目录
func writeFiles(t *testing.T, files map[string]string) string {
	dir := t.TempDir()
	for name, content := range files {
		path := filepath.Join(dir, name)
		require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o755))
		require.NoError(t, os.WriteFile(path, []byte(content), 0o644))
	}
	return dir
}

// Run 只在 mihomo ap ... 时接管进程；其他命令行必须原样放行，否则会把主程序的退出码吞掉
func TestRunIgnoresOtherArgs(t *testing.T) {
	Run(nil)
	Run([]string{"mihomo"})
	Run([]string{"mihomo", "-v"})
	Run([]string{"mihomo", "yq", "ap"})
}

func TestUnknownCommand(t *testing.T) {
	r := runAP(t, "", "nope")
	require.Equal(t, exitUsage, r.code)
	require.Contains(t, r.stderr, "usage: mihomo ap")
}
