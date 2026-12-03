package install_test

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/install"
	installmocks "github.com/hubloo/hubloo/internal/install/mocks"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

const (
	startingLine = `{"level":"info","version":"1.4.0","time":"2026-12-03T10:00:00Z","message":"starting"}`
	socketLine   = `{"level":"info","address":"unix:/data/hubloo.sock","time":"2026-12-03T10:00:00Z","message":"listening"}`
	networkLine  = `{"level":"info","address":":7443","time":"2026-12-03T10:00:00Z","message":"listening"}`
)

// app is the registration of the service of the app.
var app = install.Registration{Loaded: true, App: "com.hubloo.app"}

// machine runs the program at exe.
type machine struct {
	system.System
	exe string
	err error
}

func (m machine) Executable() (string, error) { return m.exe, m.err }

func (machine) EvalSymlinks(path string) (string, error) {
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", errors.New("no such file")
	}
	return resolved, nil
}

func (machine) IsExecutable(path string) bool { return system.New().IsExecutable(path) }

// rig is a Mac whose service and runner to install wait in src.
type rig struct {
	home      string
	src       string
	manager   *installmocks.ServiceManager
	installer install.Installer
	out       bytes.Buffer
}

func newRig(t *testing.T) *rig {
	t.Helper()
	r := &rig{home: t.TempDir(), src: t.TempDir(), manager: installmocks.NewServiceManager(t)}
	writeBinary(t, filepath.Join(r.src, install.ServiceName), "service 1.4.0")
	writeBinary(t, filepath.Join(r.src, install.RunnerName), "runner 1.4.0")
	r.installer = r.on(filepath.Join(r.src, install.ServiceName), "darwin", 5*time.Second)
	r.manager.EXPECT().Path(install.Label).Return("/agents/com.hubloo.service.plist").Maybe()
	return r
}

func (r *rig) on(exe, goos string, timeout time.Duration) install.Installer {
	return install.NewInstallerOn(r.manager, machine{exe: exe}, r.home, goos, timeout)
}

func writeBinary(t *testing.T, path, content string) {
	t.Helper()
	require.NoError(t, os.WriteFile(path, []byte(content), 0o755)) //nolint:gosec // an executable
}

// appendLog appends lines to the log of the service, as the service writes them.
func appendLog(t *testing.T, path string, lines ...string) {
	t.Helper()
	require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o700))
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	require.NoError(t, err)
	for _, line := range lines {
		_, err = f.WriteString(line + "\n")
		require.NoError(t, err)
	}
	require.NoError(t, f.Close())
}

// starts makes the service log lines once started by the call.
func (r *rig) starts(t *testing.T, call *installmocks.ServiceManager_Start_Call, lines ...string) {
	t.Helper()
	call.RunAndReturn(func(context.Context, string) error {
		appendLog(t, install.LogPath(r.home), lines...)
		return nil
	})
}

func read(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	require.NoError(t, err)
	return string(data)
}

func TestInstallCopiesTheBinariesDefinesTheJobAndWaitsUntilItListens(t *testing.T) {
	r := newRig(t)
	// A log left by an earlier install says nothing of this one.
	appendLog(t, install.LogPath(r.home), socketLine, networkLine)
	network := install.Network{Mode: install.ModeMTLS, Address: ":7443", PublicURL: "https://100.96.140.41:7443"}
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	var defined install.Job
	r.manager.EXPECT().Define(mock.Anything, mock.Anything).RunAndReturn(func(_ context.Context, job install.Job) error {
		defined = job
		return nil
	})
	start := r.manager.EXPECT().Start(mock.Anything, install.Label)
	r.starts(t, start, `{"level":"info","message":"migrated"}`, socketLine, networkLine)

	require.NoError(t, r.installer.Install(t.Context(), network, false, &r.out))

	dir := install.Dir(r.home)
	assert.Equal(t, filepath.Join(r.home, ".local", "opt", "hubloo"), dir)
	assert.Equal(t, "service 1.4.0", read(t, filepath.Join(dir, "hubloo")))
	assert.Equal(t, "runner 1.4.0", read(t, filepath.Join(dir, "hubloo-runner")))
	info, err := os.Stat(filepath.Join(dir, "hubloo-runner"))
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o755), info.Mode().Perm())
	logPath := filepath.Join(r.home, "Library", "Logs", "Hubloo", "hubloo.log")
	assert.Equal(t, install.Job{
		Label: "com.hubloo.service", Program: filepath.Join(dir, "hubloo"),
		Arguments: []string{"serve", "--log-file", logPath},
		Environment: map[string]string{
			"HUBLOO_NETWORK": "mtls", "HUBLOO_NETWORK_ADDRESS": ":7443", "HUBLOO_PUBLIC_URL": "https://100.96.140.41:7443",
		},
		LogPath: logPath,
	}, defined)
	out := r.out.String()
	assert.Contains(t, out, "installed hubloo dev in "+dir+"\n")
	assert.Contains(t, out, "job com.hubloo.service: /agents/com.hubloo.service.plist\n")
	assert.Contains(t, out, "network: mtls on :7443, reached at https://100.96.140.41:7443\n")
	assert.True(t, strings.HasSuffix(out, "listening on unix:/data/hubloo.sock and :7443\n"), out)
	assert.NotContains(t, out, "warning")
}

func TestInstallWithoutANetworkWaitsForTheSocketOnly(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Define(mock.Anything, mock.MatchedBy(func(job install.Job) bool {
		return len(job.Environment) == 0
	})).Return(nil)
	r.starts(t, r.manager.EXPECT().Start(mock.Anything, install.Label), socketLine)

	require.NoError(t, r.installer.Install(t.Context(), install.Network{}, false, &r.out))

	assert.Contains(t, r.out.String(), "network: off: the service listens on its socket only\n")
	assert.Contains(t, r.out.String(), "listening on unix:/data/hubloo.sock\n")
}

func TestInstallAgainKeepsTheInstalledBinaries(t *testing.T) {
	r := newRig(t)
	dir := install.Dir(r.home)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	writeBinary(t, filepath.Join(dir, "hubloo"), "installed service")
	writeBinary(t, filepath.Join(dir, "hubloo-runner"), "installed runner")
	before, err := os.Stat(filepath.Join(dir, "hubloo"))
	require.NoError(t, err)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Define(mock.Anything, mock.Anything).Return(nil)
	r.starts(t, r.manager.EXPECT().Start(mock.Anything, install.Label), socketLine, networkLine)
	installed := r.on(filepath.Join(dir, "hubloo"), "darwin", 5*time.Second)

	require.NoError(t, installed.Install(t.Context(), install.Network{Mode: install.ModeCloudflare}, false, &r.out))

	after, err := os.Stat(filepath.Join(dir, "hubloo"))
	require.NoError(t, err)
	assert.True(t, os.SameFile(before, after), "the running binary is left in place")
	assert.Equal(t, "installed runner", read(t, filepath.Join(dir, "hubloo-runner")))
	assert.Contains(t, r.out.String(), "network: cloudflare on 127.0.0.1, port of :7443, no public URL")
}

func TestInstallRefusesWhereTheAppRunsItsService(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(app, nil)

	err := r.installer.Install(t.Context(), install.Network{}, false, &r.out)

	require.ErrorIs(t, err, install.ErrAppService)
	assert.Contains(t, err.Error(), "the app com.hubloo.app registered the service of this Mac (com.hubloo.service)")
	assert.Contains(t, err.Error(), "--force")
	assert.NoDirExists(t, install.Dir(r.home))
}

func TestInstallReplacesTheServiceOfTheAppWhenForced(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(app, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Define(mock.Anything, mock.Anything).Return(nil)
	r.starts(t, r.manager.EXPECT().Start(mock.Anything, install.Label), socketLine)

	require.NoError(t, r.installer.Install(t.Context(), install.Network{}, true, &r.out))

	assert.Contains(t, r.out.String(), "warning: replaced the service the app com.hubloo.app registered, until it registers it again")
}

func TestInstallRefusesOutsideMacOS(t *testing.T) {
	r := newRig(t)

	err := r.on("/opt/hubloo", "linux", time.Second).Install(t.Context(), install.Network{}, false, &r.out)

	require.ErrorIs(t, err, install.ErrUnsupported)
}

func TestInstallRefusesAnInvalidNetwork(t *testing.T) {
	r := newRig(t)

	err := r.installer.Install(t.Context(), install.Network{Mode: "tailscale"}, false, &r.out)

	require.ErrorIs(t, err, install.ErrInvalidNetwork)
}

func TestInstallFailsWithoutBinariesToCopy(t *testing.T) {
	for name, exe := range map[string]machine{
		"no executable": {err: errors.New("unknown")},
		"missing":       {exe: "/nowhere/hubloo"},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
			installer := install.NewInstallerOn(r.manager, exe, r.home, "darwin", time.Second)

			require.ErrorContains(t, installer.Install(t.Context(), install.Network{}, false, &r.out), "find the running binary")
		})
	}
	t.Run("no runner", func(t *testing.T) {
		r := newRig(t)
		require.NoError(t, os.Remove(filepath.Join(r.src, install.RunnerName)))
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)

		err := r.installer.Install(t.Context(), install.Network{}, false, &r.out)

		require.ErrorContains(t, err, "no hubloo-runner next to")
	})
}

func TestInstallReportsWhatLaunchdRefuses(t *testing.T) {
	refused := errors.New("refused")
	for name, tc := range map[string]struct {
		setup func(m *installmocks.ServiceManager)
		want  string
	}{
		"loaded": {
			setup: func(m *installmocks.ServiceManager) {
				m.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, refused)
			},
			want: "look for the service of the app: refused",
		},
		"stop": {
			setup: func(m *installmocks.ServiceManager) {
				m.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
				m.EXPECT().Stop(mock.Anything, install.Label).Return(refused)
			},
			want: "stop the service running before: refused",
		},
		"define": {
			setup: func(m *installmocks.ServiceManager) {
				m.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
				m.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
				m.EXPECT().Define(mock.Anything, mock.Anything).Return(refused)
			},
			want: "define the job com.hubloo.service: refused",
		},
		"start": {
			setup: func(m *installmocks.ServiceManager) {
				m.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
				m.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
				m.EXPECT().Define(mock.Anything, mock.Anything).Return(nil)
				m.EXPECT().Start(mock.Anything, install.Label).Return(refused)
			},
			want: "start the job com.hubloo.service: refused",
		},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			tc.setup(r.manager)

			require.ErrorContains(t, r.installer.Install(t.Context(), install.Network{}, false, &r.out), tc.want)
		})
	}
}

func TestInstallFailsWhenTheServiceCannotStart(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Define(mock.Anything, mock.Anything).Return(nil)
	r.starts(t, r.manager.EXPECT().Start(mock.Anything, install.Label), startingLine, socketLine,
		"hubloo: start the service: listen on :7443: address already in use")

	err := r.installer.Install(t.Context(), install.Network{Mode: install.ModeMTLS}, false, &r.out)

	require.ErrorIs(t, err, install.ErrNotStarted)
	assert.Contains(t, err.Error(), "the service could not start: start the service: listen on :7443: address already in use")
	assert.Contains(t, err.Error(), "hubloo uninstall")
}

func TestInstallFailsWhenTheServiceNeverListens(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Define(mock.Anything, mock.Anything).Return(nil)
	r.starts(t, r.manager.EXPECT().Start(mock.Anything, install.Label), socketLine)
	installer := r.on(filepath.Join(r.src, install.ServiceName), "darwin", 50*time.Millisecond)

	err := installer.Install(t.Context(), install.Network{Mode: install.ModeMTLS}, false, &r.out)

	require.ErrorIs(t, err, install.ErrNotStarted)
	assert.Contains(t, err.Error(), "did not say it listens")
	assert.Contains(t, err.Error(), install.LogPath(r.home))
}

func TestUninstallRemovesTheJobAndTheBinariesAndKeepsTheRest(t *testing.T) {
	r := newRig(t)
	dir := install.Dir(r.home)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	writeBinary(t, filepath.Join(dir, "hubloo"), "service")
	writeBinary(t, filepath.Join(dir, "hubloo-runner"), "runner")
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{
		Loaded: true, FromDefinition: true,
	}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Undefine(mock.Anything, install.Label).Return(nil)

	require.NoError(t, r.installer.Uninstall(t.Context(), &r.out))

	assert.NoDirExists(t, dir)
	assert.Contains(t, r.out.String(), "removed the job com.hubloo.service and the binaries of "+dir)
	assert.Contains(t, r.out.String(), "kept the data of the service")
}

func TestUninstallRemovesWhatAnUpdateCutOffLeft(t *testing.T) {
	r := newRig(t)
	dir := install.Dir(r.home)
	require.NoError(t, os.MkdirAll(filepath.Join(dir, ".update-123"), 0o700))
	for _, name := range []string{"hubloo", "hubloo-runner", "hubloo.previous", "hubloo-runner.previous", ".update-123/hubloo"} {
		writeBinary(t, filepath.Join(dir, name), name)
	}
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(ours, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Undefine(mock.Anything, install.Label).Return(nil)

	require.NoError(t, r.installer.Uninstall(t.Context(), &r.out))

	assert.NoDirExists(t, dir)
}

func TestUninstallKeepsAFolderHoldingSomethingElse(t *testing.T) {
	r := newRig(t)
	dir := install.Dir(r.home)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(dir, "notes"), nil, 0o600))
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Undefine(mock.Anything, install.Label).Return(nil)

	require.NoError(t, r.installer.Uninstall(t.Context(), &r.out))

	assert.FileExists(t, filepath.Join(dir, "notes"))
}

func TestUninstallLeavesTheServiceOfTheAppAlone(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(app, nil)
	r.manager.EXPECT().Undefine(mock.Anything, install.Label).Return(nil)

	require.NoError(t, r.installer.Uninstall(t.Context(), &r.out))

	assert.Contains(t, r.out.String(), "left alone the service the app com.hubloo.app registered\n")
}

func TestUninstallReportsWhatFails(t *testing.T) {
	refused := errors.New("refused")
	t.Run("registration", func(t *testing.T) {
		r := newRig(t)
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, refused)

		require.ErrorContains(t, r.installer.Uninstall(t.Context(), &r.out), "look for the job com.hubloo.service: refused")
	})
	t.Run("report", func(t *testing.T) {
		r := newRig(t)
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(app, nil)

		require.ErrorContains(t, r.installer.Uninstall(t.Context(), failingWriter{}), "write the report")
	})
	t.Run("stop", func(t *testing.T) {
		r := newRig(t)
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
		r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(refused)

		require.ErrorContains(t, r.installer.Uninstall(t.Context(), &r.out), "stop the job com.hubloo.service: refused")
	})
	t.Run("undefine", func(t *testing.T) {
		r := newRig(t)
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
		r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
		r.manager.EXPECT().Undefine(mock.Anything, install.Label).Return(refused)

		require.ErrorContains(t, r.installer.Uninstall(t.Context(), &r.out), "remove the job com.hubloo.service: refused")
	})
	t.Run("binary", func(t *testing.T) {
		r := newRig(t)
		// A folder in place of a binary cannot be removed as one.
		require.NoError(t, os.MkdirAll(filepath.Join(install.Dir(r.home), "hubloo", "inside"), 0o755))
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
		r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
		r.manager.EXPECT().Undefine(mock.Anything, install.Label).Return(nil)

		require.ErrorContains(t, r.installer.Uninstall(t.Context(), &r.out), "remove hubloo")
	})
}

func TestInstalledReadsTheNetworkOfTheJob(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{
		Environment: map[string]string{"HUBLOO_NETWORK": "cloudflare", "HUBLOO_NETWORK_ADDRESS": "127.0.0.1:8080"},
	}, nil)

	network, err := r.installer.Installed(t.Context())

	require.NoError(t, err)
	assert.Equal(t, install.Network{Mode: install.ModeCloudflare, Address: "127.0.0.1:8080"}, network)
}

func TestInstalledFailsWithoutAJob(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, install.ErrNotDefined).Once()
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, errors.New("unreadable")).Once()

	_, err := r.installer.Installed(t.Context())
	require.ErrorIs(t, err, install.ErrNotInstalled)
	_, err = r.installer.Installed(t.Context())
	require.ErrorContains(t, err, "read the job com.hubloo.service: unreadable")
	require.NotErrorIs(t, err, install.ErrNotInstalled)
}

// ours is the registration of the job hubloo install defined, its service running.
var ours = install.Registration{Loaded: true, FromDefinition: true, Running: true}

func TestRestartTerminatesTheServiceAndKeepsItsJobLoaded(t *testing.T) {
	r := newRig(t)
	appendLog(t, install.LogPath(r.home), startingLine, socketLine, networkLine)
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{
		Environment: map[string]string{"HUBLOO_NETWORK": "mtls"},
	}, nil)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(ours, nil)
	r.manager.EXPECT().Terminate(mock.Anything, install.Label).RunAndReturn(func(context.Context, string) error {
		// The old process stops, failing as it does; launchd starts the new one.
		appendLog(t, install.LogPath(r.home), `{"level":"info","message":"stopped"}`,
			"hubloo: stop the service: stop the server: context deadline exceeded", startingLine, socketLine,
			`{"level":"info","address":"100.96.140.41:7443","message":"listening"}`)
		return nil
	})

	require.NoError(t, r.installer.Restart(t.Context(), &r.out))

	assert.Equal(t, "listening on unix:/data/hubloo.sock and 100.96.140.41:7443\n", r.out.String())
}

func TestRestartStartsAServiceThatDoesNotRun(t *testing.T) {
	t.Run("job booted out", func(t *testing.T) {
		r := newRig(t)
		r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, nil)
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
		r.starts(t, r.manager.EXPECT().Start(mock.Anything, install.Label), startingLine, socketLine)

		require.NoError(t, r.installer.Restart(t.Context(), &r.out))

		assert.Equal(t, "listening on unix:/data/hubloo.sock\n", r.out.String())
	})
	t.Run("job loaded", func(t *testing.T) {
		r := newRig(t)
		r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, nil)
		r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{
			Loaded: true, FromDefinition: true,
		}, nil)
		r.manager.EXPECT().Kickstart(mock.Anything, install.Label).RunAndReturn(func(context.Context, string) error {
			appendLog(t, install.LogPath(r.home), startingLine, socketLine)
			return nil
		})

		require.NoError(t, r.installer.Restart(t.Context(), &r.out))

		assert.Equal(t, "listening on unix:/data/hubloo.sock\n", r.out.String())
	})
}

func TestRestartFailsWhenTheNewProcessCannotStart(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, nil)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(ours, nil)
	r.manager.EXPECT().Terminate(mock.Anything, install.Label).RunAndReturn(func(context.Context, string) error {
		appendLog(t, install.LogPath(r.home), startingLine, "hubloo: another hubloo service is running (SERVICE_RUNNING)")
		return nil
	})

	err := r.installer.Restart(t.Context(), &r.out)

	require.ErrorIs(t, err, install.ErrNotStarted)
	assert.Contains(t, err.Error(), "another hubloo service is running")
}

func TestStateSaysHowTheInstalledServiceStands(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{
		Environment: map[string]string{"HUBLOO_NETWORK": "cloudflare"},
	}, nil)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{
		Loaded: true, FromDefinition: true,
	}, nil)

	state, err := r.installer.State(t.Context())

	require.NoError(t, err)
	assert.Equal(t, install.State{Network: install.Network{Mode: install.ModeCloudflare}, Loaded: true}, state)
}

func TestRestartRefusesToRestartTheServiceOfTheApp(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, nil)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{Loaded: true}, nil).Once()

	err := r.installer.Restart(t.Context(), &r.out)

	require.ErrorIs(t, err, install.ErrAppService)
	assert.Contains(t, err.Error(), "another program registered the service of this Mac")
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, errors.New("refused")).Once()
	require.ErrorContains(t, r.installer.Restart(t.Context(), &r.out), "look for the job com.hubloo.service: refused")
}

func TestRestartFailsWithoutAnInstalledService(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, install.ErrNotDefined)

	require.ErrorIs(t, r.installer.Restart(t.Context(), &r.out), install.ErrNotInstalled)
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("closed") }

func TestInstallReportsAWriterThatFails(t *testing.T) {
	r := newRig(t)
	r.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, nil)
	r.manager.EXPECT().Stop(mock.Anything, install.Label).Return(nil)
	r.manager.EXPECT().Define(mock.Anything, mock.Anything).Return(nil)

	require.ErrorContains(t, r.installer.Install(t.Context(), install.Network{}, false, failingWriter{}), "write the report")
}

func TestReplaceFileFailsWhereItCannotWrite(t *testing.T) {
	err := install.ReplaceFile(filepath.Join(t.TempDir(), "missing", "hubloo"), strings.NewReader("new"))

	require.ErrorContains(t, err, "create a file next to")
}

func TestReplaceFileLeavesNothingBehindAfterAFailedRead(t *testing.T) {
	dir := t.TempDir()

	err := install.ReplaceFile(filepath.Join(dir, "hubloo"), failingReader{})

	require.ErrorContains(t, err, "write")
	entries, readErr := os.ReadDir(dir)
	require.NoError(t, readErr)
	assert.Empty(t, entries)
}

type failingReader struct{}

func (failingReader) Read([]byte) (int, error) { return 0, errors.New("cut off") }
