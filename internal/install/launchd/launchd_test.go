package launchd_test

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/internal/install/launchd"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// fakeLaunchctl is a launchctl that logs its arguments to calls, prints the file named after its
// subcommand with .out, and exits with the next status of the file named after it with .codes,
// the last one over and over, 0 without the file; any other status comes with a line on its
// stderr.
const fakeLaunchctl = `#!/bin/sh
dir="$(dirname "$0")"
echo "$*" >>"$dir/calls"
codes="$dir/$1.codes"
code=0
if [ -f "$codes" ]; then
  code="$(head -n 1 "$codes")"
  if [ "$(wc -l <"$codes")" -gt 1 ]; then
    tail -n +2 "$codes" >"$codes.next" && mv "$codes.next" "$codes"
  fi
fi
if [ "$code" = 0 ]; then
  [ -f "$dir/$1.out" ] && cat "$dir/$1.out"
else
  echo "launchctl $1 refused with $code" >&2
fi
exit "$code"
`

type rig struct {
	home    string
	bin     string
	manager install.ServiceManager
}

func newRig(t *testing.T) *rig {
	t.Helper()
	r := &rig{home: t.TempDir(), bin: t.TempDir()}
	launchctl := filepath.Join(r.bin, "launchctl")
	require.NoError(t, os.WriteFile(launchctl, []byte(fakeLaunchctl), 0o755)) //nolint:gosec // an executable
	r.manager = launchd.NewWithin(launchctl, r.home, 501, system.New(), time.Millisecond, time.Second)
	return r
}

// answers makes launchctl exit with codes for its subcommand, one per call.
func (r *rig) answers(t *testing.T, subcommand string, codes ...string) {
	t.Helper()
	require.NoError(t, os.WriteFile(filepath.Join(r.bin, subcommand+".codes"), []byte(strings.Join(codes, "\n")+"\n"), 0o600))
}

func (r *rig) calls(t *testing.T) []string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(r.bin, "calls"))
	if os.IsNotExist(err) {
		return nil
	}
	require.NoError(t, err)
	return strings.Split(strings.TrimSpace(string(data)), "\n")
}

func job(home string) install.Job {
	return install.Job{
		Label:       install.Label,
		Program:     filepath.Join(home, ".local/opt/hubloo/hubloo"),
		Arguments:   []string{"serve", "--log-file", filepath.Join(home, "Library/Logs/Hubloo/hubloo.log")},
		Environment: map[string]string{"HUBLOO_NETWORK": "mtls", "HUBLOO_PUBLIC_URL": "https://example.com/?a=1&b=<2>"},
		LogPath:     filepath.Join(home, "Library/Logs/Hubloo/hubloo.log"),
	}
}

func TestDefineWritesTheLaunchAgentAndReadsItBack(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	want := job(r.home)

	require.NoError(t, r.manager.Define(t.Context(), want))

	path := filepath.Join(r.home, "Library", "LaunchAgents", "com.hubloo.service.plist")
	assert.Equal(t, path, r.manager.Path(install.Label))
	info, err := os.Stat(path)
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o644), info.Mode().Perm())
	got, err := r.manager.Definition(t.Context(), install.Label)
	require.NoError(t, err)
	assert.Equal(t, want, got)
	entries, err := os.ReadDir(filepath.Dir(path))
	require.NoError(t, err)
	assert.Len(t, entries, 1, "no temporary file is left")
	assert.Empty(t, r.calls(t), "defining loads nothing")
}

func TestDefineReplacesTheDefinition(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	first := job(r.home)
	require.NoError(t, r.manager.Define(t.Context(), first))
	second := first
	second.Environment = nil

	require.NoError(t, r.manager.Define(t.Context(), second))

	got, err := r.manager.Definition(t.Context(), install.Label)
	require.NoError(t, err)
	assert.Empty(t, got.Environment)
}

func TestDefineRefusesAJobLaunchdCouldNotRun(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	for _, broken := range []install.Job{
		{Program: "/opt/hubloo", LogPath: "/var/log/hubloo.log"},
		{Label: install.Label, Program: "hubloo", LogPath: "/var/log/hubloo.log"},
		{Label: install.Label, Program: "/opt/hubloo", LogPath: "~/Library/Logs/hubloo.log"},
	} {
		require.ErrorIs(t, r.manager.Define(t.Context(), broken), launchd.ErrMalformed)
	}
}

func TestDefineFailsWhereItCannotWrite(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	require.NoError(t, os.MkdirAll(filepath.Join(r.home, "Library"), 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(r.home, "Library", "LaunchAgents"), nil, 0o600))

	require.Error(t, r.manager.Define(t.Context(), job(r.home)))
}

func TestDefinitionOfAMissingJob(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	_, err := r.manager.Definition(t.Context(), install.Label)

	require.ErrorIs(t, err, install.ErrNotDefined)
}

func TestDefinitionReadsAJobWrittenElsewhere(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	agents := filepath.Join(r.home, "Library", "LaunchAgents")
	require.NoError(t, os.MkdirAll(agents, 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(agents, "com.example.job.plist"), []byte(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>com.example.job</string>
	<key>Program</key><string>/usr/local/bin/job</string>
	<key>ProgramArguments</key><array><string>job</string><string>--quiet</string></array>
	<key>ThrottleInterval</key><integer>30</integer>
	<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
	<key>StandardErrorPath</key><string>/tmp/job.log</string>
</dict>
</plist>`), 0o600))

	got, err := r.manager.Definition(t.Context(), "com.example.job")

	require.NoError(t, err)
	assert.Equal(t, install.Job{
		Label: "com.example.job", Program: "/usr/local/bin/job", Arguments: []string{"--quiet"},
		Environment: map[string]string{}, LogPath: "/tmp/job.log",
	}, got)
}

func TestDefinitionRefusesWhatIsNotTheDefinitionOfAJob(t *testing.T) {
	t.Parallel()
	for name, content := range map[string]string{
		"not xml":            "nope",
		"no dict":            `<plist version="1.0"><array/></plist>`,
		"no label":           `<plist><dict><key>Program</key><string>/bin/job</string></dict></plist>`,
		"no program":         `<plist><dict><key>Label</key><string>x</string></dict></plist>`,
		"argument not text":  `<plist><dict><key>Label</key><string>x</string><key>ProgramArguments</key><array><true/></array></dict></plist>`,
		"variable not text":  `<plist><dict><key>Label</key><string>x</string><key>Program</key><string>/j</string><key>EnvironmentVariables</key><dict><key>A</key><array/></dict></dict></plist>`,
		"value without key":  `<plist><dict><string>x</string></dict></plist>`,
		"cut off":            `<plist><dict><key>Label</key><string>x</string>`,
		"cut off in array":   `<plist><dict><key>A</key><array><string>x</string>`,
		"cut off in boolean": `<plist><dict><key>A</key><true>`,
		"broken text":        `<plist><dict><key>Label</key><string>x</wrong></dict></plist>`,
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			agents := filepath.Join(r.home, "Library", "LaunchAgents")
			require.NoError(t, os.MkdirAll(agents, 0o755))
			require.NoError(t, os.WriteFile(filepath.Join(agents, "x.plist"), []byte(content), 0o600))

			_, err := r.manager.Definition(t.Context(), "x")

			require.ErrorIs(t, err, launchd.ErrMalformed)
		})
	}
}

func TestDefinitionFailsOnAFileItCannotRead(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	require.NoError(t, os.MkdirAll(r.manager.Path(install.Label), 0o755))

	_, err := r.manager.Definition(t.Context(), install.Label)

	require.ErrorContains(t, err, "read the definition")
}

func TestUndefineRemovesTheDefinition(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	require.NoError(t, r.manager.Define(t.Context(), job(r.home)))

	require.NoError(t, r.manager.Undefine(t.Context(), install.Label))
	require.NoError(t, r.manager.Undefine(t.Context(), install.Label), "nothing to remove is fine")

	assert.NoFileExists(t, r.manager.Path(install.Label))
}

func TestUndefineFailsOnWhatItCannotRemove(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	require.NoError(t, os.MkdirAll(filepath.Join(r.manager.Path(install.Label), "inside"), 0o755))

	require.ErrorContains(t, r.manager.Undefine(t.Context(), install.Label), "remove the definition")
}

func TestStartEnablesThenBootstrapsTheJob(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	require.NoError(t, r.manager.Start(t.Context(), install.Label))

	assert.Equal(t, []string{
		"enable gui/501/com.hubloo.service",
		"bootstrap gui/501 " + r.manager.Path(install.Label),
	}, r.calls(t))
}

func TestStartSaysWhatLaunchctlSaid(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "bootstrap", "5")

	err := r.manager.Start(t.Context(), install.Label)

	require.ErrorContains(t, err, "launchctl bootstrap failed with status 5: launchctl bootstrap refused with 5")
	require.ErrorContains(t, err, "graphical session")
}

func TestStartFailsWhenTheJobCannotBeEnabled(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "enable", "1")

	require.ErrorContains(t, r.manager.Start(t.Context(), install.Label), "launchctl enable failed with status 1")
	assert.Len(t, r.calls(t), 1, "nothing is bootstrapped")
}

func TestStopBootsTheJobOutAndWaitsUntilItIsGone(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "bootout", "36")
	r.answers(t, "print", "0", "0", "113")

	require.NoError(t, r.manager.Stop(t.Context(), install.Label))

	assert.Equal(t, []string{
		"bootout gui/501/com.hubloo.service",
		"print gui/501/com.hubloo.service",
		"print gui/501/com.hubloo.service",
		"print gui/501/com.hubloo.service",
	}, r.calls(t))
}

func TestStopIsFineWithAJobNotLoaded(t *testing.T) {
	t.Parallel()
	for _, code := range []string{"3", "113"} {
		r := newRig(t)
		r.answers(t, "bootout", code)

		require.NoError(t, r.manager.Stop(t.Context(), install.Label))
		assert.Len(t, r.calls(t), 1)
	}
}

func TestStopFailsOnWhatLaunchctlRefuses(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "bootout", "1")

	require.ErrorContains(t, r.manager.Stop(t.Context(), install.Label), "launchctl bootout failed with status 1")
}

func TestStopGivesUpOnAJobThatStaysLoaded(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "print", "0")
	manager := launchd.NewWithin(filepath.Join(r.bin, "launchctl"), r.home, 501, system.New(), 10*time.Millisecond,
		50*time.Millisecond)

	require.ErrorContains(t, manager.Stop(t.Context(), install.Label), "still loaded")
}

func TestStopFailsWhenLaunchdCannotSay(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "print", "1")

	require.ErrorContains(t, r.manager.Stop(t.Context(), install.Label), "launchctl print failed with status 1")
}

func TestStopEndsWithItsContext(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "print", "0")
	ctx, cancel := context.WithCancel(t.Context())
	manager := launchd.NewWithin(filepath.Join(r.bin, "launchctl"), r.home, 501, cancelling{cancel: cancel}, time.Hour, time.Hour)

	require.ErrorIs(t, manager.Stop(ctx, install.Label), context.Canceled)
}

// cancelling runs commands, then cancels a context once one has run.
type cancelling struct {
	system.System
	cancel context.CancelFunc
}

func (c cancelling) Output(ctx context.Context, path string, args ...string) ([]byte, error) {
	defer c.cancel()
	return system.New().Output(ctx, path, args...)
}

func TestTerminateSendsSIGTERMToTheJobItKeepsLoaded(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	require.NoError(t, r.manager.Terminate(t.Context(), install.Label))

	assert.Equal(t, []string{"kill SIGTERM gui/501/com.hubloo.service"}, r.calls(t))
}

func TestTerminateIsFineWithAProgramThatDoesNotRun(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "kill", "3", "113")

	require.NoError(t, r.manager.Terminate(t.Context(), install.Label))
	require.ErrorContains(t, r.manager.Terminate(t.Context(), install.Label), "launchctl kill failed with status 113")
}

func TestKickstartStartsTheProgramOfTheJob(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "kickstart", "0", "113")

	require.NoError(t, r.manager.Kickstart(t.Context(), install.Label))
	require.ErrorContains(t, r.manager.Kickstart(t.Context(), install.Label), "launchctl kickstart failed with status 113")
	assert.Equal(t, "kickstart gui/501/com.hubloo.service", r.calls(t)[0])
}

// prints makes launchctl print say text of the job.
func (r *rig) prints(t *testing.T, text string) {
	t.Helper()
	require.NoError(t, os.WriteFile(filepath.Join(r.bin, "print.out"), []byte(text), 0o600))
}

func TestRegistrationOfTheServiceOfTheApp(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.prints(t, `gui/501/com.hubloo.service = {
	active count = 1
	path = (submitted by smd.40687)
	type = Submitted
	managed_by = com.apple.xpc.ServiceManagement
	state = running

	program identifier = Contents/Helpers/hubloo (mode: 2)
	parent bundle identifier = com.hubloo.app
	parent bundle version = 0.1.2
	arguments = {
		hubloo
		serve
	}
}
`)

	registration, err := r.manager.Registration(t.Context(), install.Label)

	require.NoError(t, err)
	assert.Equal(t, install.Registration{Loaded: true, App: "com.hubloo.app", Running: true}, registration)
	assert.True(t, registration.Foreign())
	assert.Equal(t, []string{"print gui/501/com.hubloo.service"}, r.calls(t))
}

func TestRegistrationOfTheLaunchAgent(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.prints(t, "gui/501/com.hubloo.service = {\n\tactive count = 1\n\tpath = "+r.manager.Path(install.Label)+
		"\n\ttype = LaunchAgent\n\tstate = running\n\tendpoints = {\n\t\tpath = /elsewhere\n\t}\n}\n")

	registration, err := r.manager.Registration(t.Context(), install.Label)

	require.NoError(t, err)
	assert.Equal(t, install.Registration{Loaded: true, FromDefinition: true, Running: true}, registration)
	assert.False(t, registration.Foreign())
}

func TestRegistrationOfAJobLoadedFromAnotherFile(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.prints(t, "gui/501/com.hubloo.service = {\n\tpath = /Library/LaunchAgents/com.hubloo.service.plist\n"+
		"\tstate = not running\n}\n")

	registration, err := r.manager.Registration(t.Context(), install.Label)

	require.NoError(t, err)
	assert.True(t, registration.Foreign())
	assert.False(t, registration.Running)
}

func TestRegistrationOfNoJob(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.answers(t, "print", "113", "5")

	registration, err := r.manager.Registration(t.Context(), install.Label)
	require.NoError(t, err)
	assert.Equal(t, install.Registration{}, registration)
	_, err = r.manager.Registration(t.Context(), install.Label)
	require.ErrorContains(t, err, "launchctl print failed with status 5")
}

func TestALaunchctlThatCannotRun(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	manager := launchd.NewWith(filepath.Join(r.bin, "missing"), r.home, 501, system.New())

	_, err := manager.Registration(t.Context(), install.Label)

	require.ErrorContains(t, err, "launchctl print")
	assert.NotNil(t, launchd.New(r.home, 501, system.New()))
}
