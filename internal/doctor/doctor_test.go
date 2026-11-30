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
	"github.com/hubloo/hubloo/internal/runner"
	runnermocks "github.com/hubloo/hubloo/internal/runner/mocks"
)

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

var (
	healthyClaude = compat.Report{
		ClaudePath: "/opt/claude", ClaudeVersion: "2.1.332", TestedVersion: "2.1.332", MinimumVersion: "2.1.0",
		Status: compat.StatusOK,
	}
	healthyRunner = runner.Info{Path: "/opt/hubloo-runner", Version: "0.4.0", ClaudeCodeVersion: "2.1.332"}
)

func TestRunPassesOnAHealthyMachine(t *testing.T) {
	dir := privateDir(t)
	d := doctor.NewDoctor(config.Config{DataDir: dir}, probe{},
		checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil))
	var out bytes.Buffer

	require.NoError(t, d.Run(t.Context(), &out))

	assert.Equal(t, strings.Join([]string{
		"✓ service  answers on unix:/tmp/hubloo.sock (version 0.4.0)",
		"✓ claude   2.1.332 at /opt/claude (minimum 2.1.0, tested 2.1.332)",
		"✓ runner   0.4.0 at /opt/hubloo-runner (tested with claude 2.1.332)",
		"✓ data     " + dir + ", private to its owner",
	}, "\n")+"\n", out.String())
	entries, err := os.ReadDir(dir)
	require.NoError(t, err)
	assert.Empty(t, entries, "the write probe is removed")
}

func TestRunWarnsWithoutFailingOnANewerClaude(t *testing.T) {
	newer := compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.2.0", TestedVersion: "2.1.332", Status: compat.StatusNewer}
	d := doctor.NewDoctor(config.Config{DataDir: privateDir(t)}, probe{},
		checkerSaying(t, newer, nil), runnerSaying(t, healthyRunner, nil))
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
		"unreadable claude": {check: compat.ErrVersionUnreadable, want: "✗ claude   cannot be checked: VERSION_UNREADABLE"},
		"incomparable claude": {
			claude: compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.1.332"}, check: compat.ErrVersionUnreadable,
			want: "✗ claude   2.1.332 at /opt/claude cannot be compared: VERSION_UNREADABLE",
		},
		"no runner": {
			claude: compat.Report{ClaudePath: "/opt/claude", ClaudeVersion: "2.1.332"}, check: runner.ErrNotFound,
			runner: runner.ErrNotFound,
			want:   "✓ claude   2.1.332 at /opt/claude, not compared: the runner cannot tell its tested version\n✗ runner   RUNNER_NOT_FOUND",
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
				checkerSaying(t, tc.claude, tc.check), runnerSaying(t, healthyRunner, tc.runner))
			var out bytes.Buffer

			err := d.Run(t.Context(), &out)

			require.ErrorIs(t, err, doctor.ErrChecksFailed)
			assert.Contains(t, err.Error(), "1 of 4 checks failed")
			assert.Contains(t, out.String(), tc.want)
		})
	}
}

func TestRunFailsOnADataDirThatCannotBeRead(t *testing.T) {
	parent := filepath.Join(t.TempDir(), "locked")
	require.NoError(t, os.Mkdir(parent, 0o700))
	require.NoError(t, os.Chmod(parent, 0o000))
	t.Cleanup(func() { _ = os.Chmod(parent, 0o700) })
	d := doctor.NewDoctor(config.Config{DataDir: filepath.Join(parent, "data")}, probe{},
		checkerSaying(t, healthyClaude, nil), runnerSaying(t, healthyRunner, nil))
	var out bytes.Buffer

	require.ErrorIs(t, d.Run(t.Context(), &out), doctor.ErrChecksFailed)
	assert.Contains(t, out.String(), "cannot be read")
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("closed") }

func TestRunReportsAWriterThatFails(t *testing.T) {
	checker := compatmocks.NewChecker(t)
	d := doctor.NewDoctor(config.Config{DataDir: privateDir(t)}, probe{}, checker, runnermocks.NewLocator(t))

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
	cmd := doctor.Command()
	var out bytes.Buffer
	cmd.SetOut(&out)
	cmd.SetContext(t.Context())

	err := cmd.RunE(cmd, nil)

	require.ErrorIs(t, err, doctor.ErrChecksFailed)
	assert.Contains(t, out.String(), "✗ service")
	assert.Contains(t, out.String(), "✗ runner")
}

func TestCommandRefusesABadConfiguration(t *testing.T) {
	t.Setenv("LOG_PRETTY", "maybe")
	cmd := doctor.Command()
	cmd.SetContext(t.Context())

	require.Error(t, cmd.RunE(cmd, nil))
}
