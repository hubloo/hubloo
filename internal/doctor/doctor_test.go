package doctor_test

import (
	"bytes"
	"context"
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/compat"
	compatmocks "github.com/hubloo/hubloo/internal/compat/mocks"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/doctor"
	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/internal/install/launchd"
	"github.com/hubloo/hubloo/internal/runner"
	runnermocks "github.com/hubloo/hubloo/internal/runner/mocks"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// notInstalled is a machine where hubloo install installed nothing.
type notInstalled struct{}

func (notInstalled) Installed(context.Context) (install.Network, error) {
	return install.Network{}, install.ErrNotInstalled
}

// noTools is a machine with no tool.
type noTools struct{}

func (noTools) Statuses(context.Context) []tool.Status { return nil }

// tools are tools that say statuses.
type tools []tool.Status

func (w tools) Statuses(context.Context) []tool.Status { return w }

// probe is a service that answers err, or its health when err is nil.
type probe struct{ err error }

func (p probe) Health(context.Context) (api.Health, error) {
	return api.Health{Status: "ok", Version: "0.4.0"}, p.err
}

func (probe) Address() string { return "unix:/tmp/hubloo.sock" }

func privateDir(t *testing.T) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "data")
	require.NoError(t, os.Mkdir(dir, 0o700))
	return dir
}

func checkerSaying(t *testing.T, report compat.Report, err error) compat.Checker {
	t.Helper()
	checker := compatmocks.NewChecker(t)
	checker.EXPECT().Check(mock.Anything).Return(report, err)
	return checker
}

func runnerSaying(t *testing.T, info runner.Info, err error) runner.Locator {
	t.Helper()
	runners := runnermocks.NewLocator(t)
	runners.EXPECT().Inspect(mock.Anything).Return(info, err)
	return runners
}

// claudeAuth is a machine whose claude at /opt/claude prints out to claude auth status --json,
// then fails with err.
type claudeAuth struct {
	system.System
	out string
	err error
}

func (c claudeAuth) Output(_ context.Context, path string, args ...string) ([]byte, error) {
	if path != "/opt/claude" || strings.Join(args, " ") != "auth status --json" {
		return nil, errors.New("unexpected command")
	}
	return []byte(c.out), c.err
}

// shell ends the line of a login that passes.
const shell = "as seen from this shell, whose environment the service under launchd does not share"

var (
	loggedIn = claudeAuth{out: `{"loggedIn":true,"authMethod":"oauth_token","apiProvider":"firstParty",` +
		`"email":"someone@example.com"}`}
	healthyClaude = compat.Report{
		ClaudePath: "/opt/claude", ClaudeVersion: "2.1.332", TestedVersion: "2.1.332", MinimumVersion: "2.1.0",
		Status: compat.StatusOK,
	}
	healthyRunner = runner.Info{Path: "/opt/hubloo-runner", Version: "0.4.0", ClaudeCodeVersion: "2.1.332"}
)

func TestRunPassesOnAHealthyMachine(t *testing.T) {
	dir := privateDir(t)
	d := doctor.NewDoctor(config.Config{DataDir: dir}, probe{},
		checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil), loggedIn, notInstalled{}, noTools{})
	var out bytes.Buffer

	require.NoError(t, d.Run(t.Context(), &out))

	assert.Equal(t, strings.Join([]string{
		"✓ service  answers on unix:/tmp/hubloo.sock (version 0.4.0)",
		"✓ claude   2.1.332 at /opt/claude (minimum 2.1.0, tested 2.1.332)",
		"✓ login    logged in (oauth_token), " + shell,
		"✓ runner   0.4.0 at /opt/hubloo-runner (tested with claude 2.1.332)",
		"✓ data     " + dir + ", private to its owner",
		"✓ network  off: no service of hubloo install here, and the service of the app opens no network port",
	}, "\n")+"\n", out.String())
	entries, err := os.ReadDir(dir)
	require.NoError(t, err)
	assert.Empty(t, entries, "the write probe is removed")
}

func TestRunWarnsWithoutFailingOnANewerClaude(t *testing.T) {
	newer := compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.2.0", TestedVersion: "2.1.332", Status: compat.StatusNewer}
	d := doctor.NewDoctor(config.Config{DataDir: privateDir(t)}, probe{},
		checkerSaying(t, newer, nil), runnerSaying(t, healthyRunner, nil), loggedIn, notInstalled{}, noTools{})
	var out bytes.Buffer

	require.NoError(t, d.Run(t.Context(), &out))

	assert.Contains(t, out.String(), "✓ claude   2.2.0 at /opt/claude, newer than the 2.1.332 the runner was tested with")
}

func TestRunFailsOnEveryBlockingProblem(t *testing.T) {
	file := filepath.Join(t.TempDir(), "file")
	require.NoError(t, os.WriteFile(file, nil, 0o600))
	open := filepath.Join(t.TempDir(), "open")
	require.NoError(t, os.Mkdir(open, 0o755)) //nolint:gosec // a directory open to others, on purpose
	readOnly := filepath.Join(t.TempDir(), "readonly")
	require.NoError(t, os.Mkdir(readOnly, 0o500))
	t.Cleanup(func() { _ = os.Chmod(readOnly, 0o700) })

	for name, tc := range map[string]struct {
		service error
		claude  compat.Report
		check   error
		runner  error
		dataDir string
		want    string
	}{
		"service down": {service: errors.New("connection refused"), want: "✗ service  does not answer on unix:/tmp/hubloo.sock: connection refused"},
		"no claude":    {claude: compat.Report{Status: compat.StatusNotFound}, want: "✗ claude   not found"},
		"old claude": {
			claude: compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.0.0", TestedVersion: "2.1.332", MinimumVersion: "2.1.0", Status: compat.StatusTooOld},
			want:   "✗ claude   2.0.0 at /opt/claude is older than the minimum 2.1.0: run claude update",
		},
		"unreadable claude": {
			check: compat.ErrVersionUnreadable,
			want:  "✗ claude   cannot be checked: VERSION_UNREADABLE\n- login    not checked without claude",
		},
		"incomparable claude": {
			claude: compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.1.332"}, check: compat.ErrVersionUnreadable,
			want: "✗ claude   2.1.332 at /opt/claude cannot be compared: VERSION_UNREADABLE",
		},
		"no runner": {
			claude: compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.1.332"}, check: runner.ErrNotFound,
			runner: runner.ErrNotFound,
			want: "✓ claude   2.1.332 at /opt/claude, not compared: the runner cannot tell its tested version\n" +
				"✓ login    logged in (oauth_token), " + shell + "\n✗ runner   RUNNER_NOT_FOUND",
		},
		"no data dir":   {dataDir: filepath.Join(t.TempDir(), "missing"), want: "does not exist: start the service"},
		"data file":     {dataDir: file, want: "is not a directory"},
		"open data dir": {dataDir: open, want: "is open to other users (0755)"},
		"read-only dir": {dataDir: readOnly, want: "is not writable"},
	} {
		t.Run(name, func(t *testing.T) {
			if tc.claude.Status == "" && tc.check == nil {
				tc.claude = healthyClaude
			}
			if tc.dataDir == "" {
				tc.dataDir = privateDir(t)
			}
			d := doctor.NewDoctor(config.Config{DataDir: tc.dataDir}, probe{err: tc.service},
				checkerSaying(t, tc.claude, tc.check), runnerSaying(t, healthyRunner, tc.runner), loggedIn, notInstalled{}, noTools{})
			var out bytes.Buffer

			err := d.Run(t.Context(), &out)

			require.ErrorIs(t, err, doctor.ErrChecksFailed)
			assert.Contains(t, err.Error(), "1 of 6 checks failed")
			assert.Contains(t, out.String(), tc.want)
		})
	}
}

func TestRunChecksThatClaudeCanAuthenticate(t *testing.T) {
	for name, tc := range map[string]struct {
		auth claudeAuth
		ok   bool
		want string
	}{
		"api key": {
			auth: claudeAuth{out: `{"loggedIn":true,"authMethod":"api_key","apiKeySource":"ANTHROPIC_API_KEY"}`},
			ok:   true, want: "✓ login    logged in (api_key), " + shell,
		},
		"another provider": {
			auth: claudeAuth{out: `{"loggedIn":false,"authMethod":"none","apiProvider":"bedrock"}`, err: errors.New("exit status 1")},
			ok:   true, want: "✓ login    uses bedrock, whose credentials are not checked, " + shell,
		},
		"odd method": {
			auth: claudeAuth{out: `{"loggedIn":true,"authMethod":"Bearer sk-ant-123"}`},
			ok:   true, want: "✓ login    logged in (unknown), " + shell,
		},
		"no login field": {
			auth: claudeAuth{out: `{"authMethod":"none"}`},
			want: "✗ login    cannot be checked: claude auth status says nothing of the login: run claude update",
		},
		"logged out": {
			auth: claudeAuth{out: `{"loggedIn":false,"authMethod":"none","apiProvider":"firstParty"}`, err: errors.New("exit status 1")},
			want: "✗ login    claude is not logged in, so sessions need either a Claude login (run claude auth login) or an API key in the settings of Hubloo",
		},
		"no status": {
			auth: claudeAuth{out: "Usage: claude [options]"},
			want: "✗ login    cannot be checked: claude auth status printed no status: run claude update",
		},
		"auth status fails": {
			auth: claudeAuth{err: errors.New("exit status 2")},
			want: "✗ login    cannot be checked: claude auth status failed: exit status 2",
		},
	} {
		t.Run(name, func(t *testing.T) {
			d := doctor.NewDoctor(config.Config{DataDir: privateDir(t)}, probe{},
				checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil), tc.auth, notInstalled{}, noTools{})
			var out bytes.Buffer

			err := d.Run(t.Context(), &out)

			if tc.ok {
				require.NoError(t, err)
			} else {
				require.ErrorIs(t, err, doctor.ErrChecksFailed)
			}
			assert.Contains(t, out.String(), tc.want+"\n")
			assert.NotContains(t, out.String(), "someone@example.com")
			assert.NotContains(t, out.String(), "sk-ant")
		})
	}
}

func TestRunFailsOnADataDirThatCannotBeRead(t *testing.T) {
	parent := filepath.Join(t.TempDir(), "locked")
	require.NoError(t, os.Mkdir(parent, 0o700))
	require.NoError(t, os.Chmod(parent, 0o000))
	t.Cleanup(func() { _ = os.Chmod(parent, 0o700) })
	d := doctor.NewDoctor(config.Config{DataDir: filepath.Join(parent, "data")}, probe{},
		checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil), loggedIn, notInstalled{}, noTools{})
	var out bytes.Buffer

	require.ErrorIs(t, d.Run(t.Context(), &out), doctor.ErrChecksFailed)
	assert.Contains(t, out.String(), "cannot be read")
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("closed") }

func TestRunReportsAWriterThatFails(t *testing.T) {
	checker := compatmocks.NewChecker(t)
	d := doctor.NewDoctor(config.Config{DataDir: privateDir(t)}, probe{}, checker, runnermocks.NewLocator(t), loggedIn, notInstalled{}, noTools{})

	require.ErrorContains(t, d.Run(t.Context(), failingWriter{}), "write the report")
}

func socketDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "doc")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

func serve(t *testing.T, socket string, handler http.HandlerFunc) {
	t.Helper()
	ln, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", socket)
	require.NoError(t, err)
	srv := &http.Server{Handler: handler} //nolint:gosec // a test server
	go func() { _ = srv.Serve(ln) }()
	t.Cleanup(func() { _ = srv.Close() })
}

func TestSocketProbeReadsTheHealthOfTheService(t *testing.T) {
	socket := filepath.Join(socketDir(t), "hubloo.sock")
	serve(t, socket, func(w http.ResponseWriter, r *http.Request) {
		assert.Equal(t, "/v1/health", r.URL.Path)
		_, _ = w.Write([]byte(`{"status":"ok","version":"0.4.0","commit":"abc"}`))
	})
	p := doctor.NewSocketProbe(socket)

	health, err := p.Health(t.Context())

	require.NoError(t, err)
	assert.Equal(t, api.Health{Status: "ok", Version: "0.4.0", Commit: "abc"}, health)
	assert.Equal(t, "unix:"+socket, p.Address())
}

func TestSocketProbeFailsOnABadAnswer(t *testing.T) {
	for name, handler := range map[string]http.HandlerFunc{
		"status": func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusServiceUnavailable) },
		"body":   func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("nope")) },
	} {
		t.Run(name, func(t *testing.T) {
			socket := filepath.Join(socketDir(t), "hubloo.sock")
			serve(t, socket, handler)

			_, err := doctor.NewSocketProbe(socket).Health(t.Context())

			require.Error(t, err)
		})
	}
}

func TestSocketProbeFailsWithoutAService(t *testing.T) {
	_, err := doctor.NewSocketProbe(filepath.Join(socketDir(t), "hubloo.sock")).Health(t.Context())

	require.ErrorContains(t, err, "ask for the health")
}

func TestCommandFailsOnAMachineWithoutService(t *testing.T) {
	t.Setenv("HUBLOO_DATA_DIR", socketDir(t))
	t.Setenv("HUBLOO_RUNNER_PATH", filepath.Join(t.TempDir(), "missing"))
	t.Setenv("PATH", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	t.Setenv("GOBIN", "")
	t.Setenv("GOPATH", t.TempDir())
	cmd := doctor.Command(launchd.New)
	var out bytes.Buffer
	cmd.SetOut(&out)
	cmd.SetContext(t.Context())

	err := cmd.RunE(cmd, nil)

	require.ErrorIs(t, err, doctor.ErrChecksFailed)
	assert.Contains(t, out.String(), "✗ service")
	assert.Contains(t, out.String(), "✗ runner")
	assert.Contains(t, out.String(), "- colony   not used: colony is neither in the PATH", "looked for from this shell")
	assert.Contains(t, out.String(), "- remember not used: remember is neither in the PATH", "looked for from this shell")
}

func TestCommandRefusesABadConfiguration(t *testing.T) {
	t.Setenv("LOG_PRETTY", "maybe")
	cmd := doctor.Command(launchd.New)
	cmd.SetContext(t.Context())

	require.Error(t, cmd.RunE(cmd, nil))
}

func TestRunSaysWhetherEachToolIsUsed(t *testing.T) {
	d := doctor.NewDoctor(config.Config{DataDir: privateDir(t)}, probe{},
		checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil), loggedIn, notInstalled{},
		tools{
			{Name: "colony", Installed: true, Version: "v0.1.0", Path: "/opt/colony"},
			{Name: "other", Reason: "other is not in the PATH"},
			{Name: "third", Installed: true, Path: "/opt/third", Problem: tool.ProblemIncompatible, Reason: "third v9 speaks v2"},
			{
				Name: "remember", Installed: true, Version: "v0.2.0", Path: "/opt/remember",
				Account: &tool.Account{Server: "https://h:7444", Name: "ada"},
			},
		})
	var out bytes.Buffer

	require.NoError(t, d.Run(t.Context(), &out), "a tool not used fails nothing")
	assert.Contains(t, out.String(), "✓ remember v0.2.0 at /opt/remember, in use, for ada at https://h:7444\n")

	assert.Contains(t, out.String(), "✓ colony   v0.1.0 at /opt/colony, in use\n")
	assert.Contains(t, out.String(), "- other    not used: other is not in the PATH\n")
	assert.Contains(t, out.String(), "- third    at /opt/third, not used: third v9 speaks v2\n")
}
