package ap

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	P "github.com/metacubex/mihomo/constant/provider"
	RP "github.com/metacubex/mihomo/rules/provider"

	"github.com/stretchr/testify/require"
)

func jsonLines(lines ...string) string {
	return strings.Join(lines, "\n") + "\n"
}

func TestMatchRegex(t *testing.T) {
	r := runAP(t, "", "match", "--regex", `^(.+\.)?example\.com$`, "example.com", "a.example.com", "example.com.cn", "1.2.3.4")
	require.Equal(t, 0, r.code, r.stderr)
	require.Equal(t, jsonLines(
		`{"host":"example.com","matched":true}`,
		`{"host":"a.example.com","matched":true}`,
		`{"host":"example.com.cn","matched":false}`,
		`{"host":"1.2.3.4","matched":false}`,
	), r.stdout)
}

func TestMatchRegexFromStdin(t *testing.T) {
	r := runAP(t, "foo.test\n\n  bar.test  \n", "match", "--regex", "^foo")
	require.Equal(t, 0, r.code, r.stderr)
	require.Equal(t, jsonLines(`{"host":"foo.test","matched":true}`, `{"host":"bar.test","matched":false}`), r.stdout)
}

func TestMatchInvalidRegex(t *testing.T) {
	r := runAP(t, "", "match", "--regex", "(unclosed", "a.test")
	require.Equal(t, exitUsage, r.code)
	require.Empty(t, r.stdout)
	require.Contains(t, r.stderr, "invalid DOMAIN-REGEX")
}

func TestMatchRuleProvider(t *testing.T) {
	var mrs bytes.Buffer
	require.NoError(t, RP.ConvertToMrs([]byte("+.example.com\nexact.test\n"), P.Domain, P.TextRule, &mrs))
	dir := writeFiles(t, map[string]string{
		"domain.txt":     "# comment\n+.example.com\nexact.test\n",
		"domain.yaml":    "payload:\n  - '+.example.com'\n  - 'exact.test'\n",
		"classical.yaml": "payload:\n  - DOMAIN-SUFFIX,example.com\n  - DOMAIN,exact.test\n  - IP-CIDR,10.0.0.0/8\n",
		"bad.txt":        "+.example.com\nbad/domain\n",
	})
	require.NoError(t, os.WriteFile(filepath.Join(dir, "domain.mrs"), mrs.Bytes(), 0o644))
	want := jsonLines(
		`{"host":"a.example.com","matched":true}`,
		`{"host":"exact.test","matched":true}`,
		`{"host":"sub.exact.test","matched":false}`,
	)
	for _, tc := range []struct{ file, behavior, format string }{
		{"domain.txt", "domain", "text"},
		{"domain.yaml", "domain", "yaml"},
		{"domain.mrs", "domain", "mrs"},
		{"classical.yaml", "classical", "yaml"},
	} {
		t.Run(tc.file, func(t *testing.T) {
			r := runAP(t, "", "match", "--rule-provider", filepath.Join(dir, tc.file), "--behavior", tc.behavior, "--format", tc.format,
				"a.example.com", "exact.test", "sub.exact.test")
			require.Equal(t, 0, r.code, r.stderr)
			require.Equal(t, want, r.stdout)
		})
	}

	t.Run("classical ip", func(t *testing.T) {
		r := runAP(t, "", "match", "--rule-provider", filepath.Join(dir, "classical.yaml"), "--behavior", "classical", "10.1.2.3", "11.1.2.3")
		require.Equal(t, 0, r.code, r.stderr)
		require.Equal(t, jsonLines(`{"host":"10.1.2.3","matched":true}`, `{"host":"11.1.2.3","matched":false}`), r.stdout)
	})
	t.Run("bad line fails", func(t *testing.T) {
		r := runAP(t, "", "match", "--rule-provider", filepath.Join(dir, "bad.txt"), "--behavior", "domain", "--format", "text", "a.example.com")
		require.Equal(t, exitUsage, r.code)
		require.Contains(t, r.stderr, "line 2")
		require.Contains(t, r.stderr, "bad/domain")
	})
	t.Run("needs exactly one matcher", func(t *testing.T) {
		r := runAP(t, "", "match", "a.test")
		require.Equal(t, exitUsage, r.code)
	})
}
