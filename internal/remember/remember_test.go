package remember_test

import (
	"cmp"
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/keystore"
	"github.com/hubloo/hubloo/internal/machine"
	machinemocks "github.com/hubloo/hubloo/internal/machine/mocks"
	"github.com/hubloo/hubloo/internal/remember"
	"github.com/hubloo/hubloo/internal/serverkey"
	serverkeymocks "github.com/hubloo/hubloo/internal/serverkey/mocks"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// defaultUser is the default user of the machines of the tests.
const defaultUser = "usr_default"

// joined is what remember status --json prints for a home joined to a server that answers.
const joined = `{"version":"v0.2.0","paired":true,"server":"https://100.96.140.41:7444","person":"ada",` +
	`"machine":"Studio de Ada","answers":true,"server_version":"v0.2.0","api":"v1","queued":0,` +
	`"credentials":{"claude-code":"own"},"problem":""}`

// patience bounds a run of the fake remember that ends on its own, long enough for a busy machine to
// assess and run its new script.
const patience = 20 * time.Second

// joinedLocally is what remember status --json --local prints for a home joined to a server, which
// it does not ask.
const joinedLocally = `{"version":"v0.3.0","paired":true,"server":"https://100.96.140.41:7444","person":"ada",` +
	`"machine":"Studio de Ada","queued":2,"problem":""}`

// fake is a remember of a temporary folder, a script that records each run and answers what its
// files say: <command>.out on stdout, <command>.err on stderr, and the exit code <command>.code; the
// command of remember status --local is status.local.
type fake struct {
	dir string
}

// script is the remember of the fake: it records its arguments, the home it is given, both on one
// line of runs that runs together do not mix, and its input, then answers.
const script = `#!/bin/sh
dir=${0%/*}
printf '%s\n' "$*" >> "$dir/calls"
printf '%s\n' "${REMEMBER_HOME-unset}" >> "$dir/homes"
printf '%s %s\n' "${REMEMBER_HOME-unset}" "$*" >> "$dir/runs"
name=$1
for arg; do [ "$arg" = --local ] && name=$1.local; done
/bin/cat > "$dir/$name.in"
[ -f "$dir/$name.sleep" ] && /bin/sleep "$(/bin/cat "$dir/$name.sleep")"
[ -f "$dir/$name.out" ] && /bin/cat "$dir/$name.out"
[ -f "$dir/$name.err" ] && /bin/cat "$dir/$name.err" >&2
[ -f "$dir/$name.code" ] && exit "$(/bin/cat "$dir/$name.code")"
exit 0
`

func newFake(t *testing.T) *fake {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "remember"), []byte(script), 0o700)) //nolint:gosec // an executable
	f := &fake{dir: dir}
	f.answer(t, "status", joined, "", 0)
	f.answer(t, "status.local", joinedLocally, "", 0)
	return f
}

// path is the executable of the fake.
func (f *fake) path() string { return filepath.Join(f.dir, "remember") }

// update puts a new copy of the fake in the place of the old one at once, as go install does.
func (f *fake) update(t *testing.T) {
	t.Helper()
	next := filepath.Join(f.dir, "remember.next")
	require.NoError(t, os.WriteFile(next, []byte(script), 0o700)) //nolint:gosec // an executable
	require.NoError(t, os.Rename(next, f.path()))
}

// answer makes command print out and errText, and exit with code.
func (f *fake) answer(t *testing.T, command, out, errText string, code int) {
	t.Helper()
	write(t, filepath.Join(f.dir, command+".out"), out)
	write(t, filepath.Join(f.dir, command+".err"), errText)
	write(t, filepath.Join(f.dir, command+".code"), strconv.Itoa(code))
}

// sleep makes command wait seconds before it answers.
func (f *fake) sleep(t *testing.T, command string, seconds int) {
	t.Helper()
	write(t, filepath.Join(f.dir, command+".sleep"), strconv.Itoa(seconds))
}

// lines returns the lines of the file of the fake named name.
func (f *fake) lines(t *testing.T, name string) []string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(f.dir, name))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	require.NoError(t, err)
	return strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
}

// runsIn returns the arguments of each run of the fake in home, unset for none.
func (f *fake) runsIn(t *testing.T, home string) []string {
	t.Helper()
	var runs []string
	for _, line := range f.lines(t, "runs") {
		if args, ok := strings.CutPrefix(line, home+" "); ok {
			runs = append(runs, args)
		}
	}
	return runs
}

// input returns what command read on its input.
func (f *fake) input(t *testing.T, command string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(f.dir, command+".in"))
	require.NoError(t, err)
	return string(data)
}

func write(t *testing.T, path, content string) {
	t.Helper()
	require.NoError(t, os.WriteFile(path, []byte(content), 0o600))
}

// environ is the environment of the agents of a test.
type environ []string

func (e environ) Environ(context.Context) []string { return e }

func (e environ) EnvironNow() []string { return e }

// slowShell is the environment of the agents of a machine whose login shell does not resolve it in
// time: Environ waits for it as long as its context lets it, EnvironNow gives the one known.
type slowShell []string

func (s slowShell) Environ(ctx context.Context) []string {
	select {
	case <-ctx.Done():
	case <-time.After(time.Minute):
	}
	return s
}

func (s slowShell) EnvironNow() []string { return s }

// rig is a machine of a test: its fake remember in the PATH of the agents, its data directory, and
// the CLI that runs it.
type rig struct {
	fake    *fake
	dataDir string
	cli     remember.CLI
	// lookups counts the looks for the default user.
	lookups *atomic.Int32
}

func newRig(t *testing.T, opts ...func(*rigOptions)) *rig {
	t.Helper()
	o := rigOptions{}
	for _, opt := range opts {
		opt(&o)
	}
	// The first run of a fake just written waits for macOS to assess it, which takes seconds while
	// other tests run: a run of remember takes its time, unless the test bounds it.
	o.options.StatusTimeout = cmp.Or(o.options.StatusTimeout, time.Minute)
	o.options.LocalStatusTimeout = cmp.Or(o.options.LocalStatusTimeout, time.Minute)
	o.options.PlugTimeout = cmp.Or(o.options.PlugTimeout, time.Minute)
	f := newFake(t)
	r := &rig{fake: f, dataDir: t.TempDir(), lookups: &atomic.Int32{}}
	var env userenv.Environment = environ{"PATH=" + f.dir, "LANG=C"}
	switch {
	case o.env != nil:
		env = o.env
	case o.slowShell:
		env = slowShell{"PATH=" + f.dir, "LANG=C"}
	}
	defaultID := func(context.Context) (string, error) {
		r.lookups.Add(1)
		return defaultUser, o.defaultErr
	}
	cfg := config.Config{DataDir: r.dataDir, HomeDir: t.TempDir()}
	r.cli = remember.NewWithOptions(system.New(), env, cfg, defaultID, o.machines, zerolog.Nop(), o.options)
	return r
}

type rigOptions struct {
	env        environ
	slowShell  bool
	defaultErr error
	machines   machine.MachineService
	options    remember.Options
}

func withEnv(env ...string) func(*rigOptions) {
	return func(o *rigOptions) { o.env = env }
}

// withSlowShell gives the rig a login shell that takes its whole time to resolve the environment of
// the agents.
func withSlowShell() func(*rigOptions) {
	return func(o *rigOptions) { o.slowShell = true }
}

func withMachines(machines machine.MachineService) func(*rigOptions) {
	return func(o *rigOptions) { o.machines = machines }
}

func withOptions(options remember.Options) func(*rigOptions) {
	return func(o *rigOptions) { o.options = options }
}

func TestFindLooksInThePathOfTheAgents(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	path, found := r.cli.Find(t.Context())

	assert.True(t, found)
	assert.Equal(t, r.fake.path(), path)
}

func TestFindLooksWhereGoInstallPutsIt(t *testing.T) {
	t.Parallel()
	f := newFake(t)
	gopath := t.TempDir()
	require.NoError(t, os.Mkdir(filepath.Join(gopath, "bin"), 0o700))
	require.NoError(t, os.Symlink(f.path(), filepath.Join(gopath, "bin", "remember")))
	r := newRig(t, withEnv("PATH=/usr/bin:/bin", "GOPATH="+gopath))

	path, found := r.cli.Find(t.Context())

	assert.True(t, found)
	assert.Equal(t, f.path(), path, "its links resolved")
}

func TestARememberNotFoundIsNotInstalled(t *testing.T) {
	t.Parallel()
	r := newRig(t, withEnv("PATH=/nowhere"))

	status := r.cli.Status(identity.WithUser(t.Context(), defaultUser))

	assert.Equal(t, tool.Status{
		Name: "remember", Title: "Remember",
		Reason: "remember is neither in the PATH nor where go install puts it (go install github.com/hubloo/remember@latest)",
	}, status)
	_, err := r.cli.Run(t.Context(), defaultUser, remember.Command{Args: []string{"status"}})
	require.ErrorIs(t, err, remember.ErrNotFound)
}

func TestTheDefaultUserKeepsTheHomeOfAShell(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	home, err := r.cli.Home(t.Context(), defaultUser)

	require.NoError(t, err)
	assert.Empty(t, home.Dir)
	assert.Empty(t, home.Env(), "remember keeps its own home: REMEMBER_HOME stays unset")
	entries, err := os.ReadDir(r.dataDir)
	require.NoError(t, err)
	assert.Empty(t, entries, "nothing is made for the default user")
}

func TestAnotherPersonHasAPrivateHomeOfTheirOwn(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	// A folder made before under another mode is made private all the same.
	require.NoError(t, os.Mkdir(filepath.Join(r.dataDir, "remember"), 0o755)) //nolint:gosec // the mode under test

	home, err := r.cli.Home(t.Context(), "usr_ada")

	require.NoError(t, err)
	want := filepath.Join(r.dataDir, "remember", "usr_ada")
	assert.Equal(t, want, home.Dir)
	assert.Equal(t, map[string]string{remember.HomeVariable: want}, home.Env())
	for _, dir := range []string{filepath.Dir(want), want} {
		info, err := os.Stat(dir)
		require.NoError(t, err)
		assert.Equal(t, os.FileMode(0o700), info.Mode().Perm(), dir)
	}
	again, err := r.cli.Home(t.Context(), "usr_ada")
	require.NoError(t, err)
	assert.Equal(t, home, again)
	assert.Equal(t, int32(1), r.lookups.Load(), "the default user is looked for once")
}

func TestAHomeIsAFolderOfTheDataDirectoryAlone(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	for _, userID := range []string{"", ".", "..", "../usr_ada", "usr/ada", ".hidden"} {
		_, err := r.cli.Home(t.Context(), userID)
		require.Error(t, err, userID)
	}
}

func TestAHomeNeedsTheDefaultUser(t *testing.T) {
	t.Parallel()
	r := newRig(t, func(o *rigOptions) { o.defaultErr = errors.New("the database is closed") })

	_, err := r.cli.Home(t.Context(), "usr_ada")

	require.ErrorContains(t, err, "the database is closed")
	status := r.cli.Status(identity.WithUser(t.Context(), "usr_ada"))
	assert.True(t, status.Installed)
	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Nil(t, r.fake.lines(t, "calls"), "remember runs for nobody it cannot place")
}

func TestTheRememberOfAShellRunsForItsUserAlone(t *testing.T) {
	t.Parallel()
	f := newFake(t)
	cli := remember.NewForShell(system.New(), environ{"PATH=" + f.dir}, config.Config{DataDir: t.TempDir()}, zerolog.Nop())
	// The first run of a fake just written waits for macOS to assess it, as for the CLI of a rig.
	remember.SetStatusTimeout(cli, time.Minute)

	home, err := cli.Home(t.Context(), "usr_ada")
	require.NoError(t, err)
	assert.Empty(t, home.Dir)

	status := cli.Status(t.Context())
	assert.True(t, status.Usable(), status.Reason)
	assert.Equal(t, []string{"unset"}, f.lines(t, "homes"))
}

func TestARememberNotToldTheDefaultUserRunsForNobody(t *testing.T) {
	t.Parallel()
	f := newFake(t)
	cli := remember.New(system.New(), environ{"PATH=" + f.dir}, config.Config{DataDir: t.TempDir()}, nil, nil, zerolog.Nop())

	_, err := cli.Home(t.Context(), "usr_ada")
	require.Error(t, err)

	status := cli.Status(identity.WithUser(t.Context(), "usr_ada"))
	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Nil(t, f.lines(t, "calls"))
}

func TestStatusOfReadsWhatRememberTellsOfTheHomeOfTheUser(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	status, err := r.cli.StatusOf(t.Context(), r.fake.path(), "usr_ada")

	require.NoError(t, err)
	assert.Equal(t, remember.Status{
		Version: "v0.2.0", Paired: true, Server: "https://100.96.140.41:7444", Person: "ada", Machine: "Studio de Ada",
		Answers: true, ServerVersion: "v0.2.0", API: "v1", Credentials: map[string]string{"claude-code": "own"},
	}, status)
	assert.True(t, status.Joined())
	assert.Equal(t, []string{"status --json"}, r.fake.lines(t, "calls"))
	assert.Equal(t, []string{filepath.Join(r.dataDir, "remember", "usr_ada")}, r.fake.lines(t, "homes"))
}

func TestLocalStatusOfReadsTheHomeAloneWithoutWaitingForTheLoginShell(t *testing.T) {
	t.Parallel()
	r := newRig(t, withSlowShell(), withOptions(remember.Options{LocalStatusTimeout: patience}))
	r.fake.sleep(t, "status", 60)

	status, err := r.cli.LocalStatusOf(t.Context(), r.fake.path(), "usr_ada")

	require.NoError(t, err, "a run that waits for the login shell runs past its time")
	assert.Equal(t, remember.Status{
		Version: "v0.3.0", Paired: true, Server: "https://100.96.140.41:7444", Person: "ada", Machine: "Studio de Ada", Queued: 2,
	}, status)
	assert.True(t, status.Joined())
	assert.Equal(t, []string{"status --json --local"}, r.fake.lines(t, "calls"))
	assert.Equal(t, []string{filepath.Join(r.dataDir, "remember", "usr_ada")}, r.fake.lines(t, "homes"))
	path, found := r.cli.FindNow(t.Context())
	assert.True(t, found)
	assert.Equal(t, r.fake.path(), path)
}

func TestARememberOlderThanTheLocalStatusSaysSo(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	for errText, older := range map[string]bool{
		"Error: unknown flag: --local\n":                                       true,
		"remember: unknown flag: --local\nUsage:\n  remember status [flags]\n": true,
		"Error: unknown flag: --json\n":                                        false,
		"Error: unknown flag: --localized\n":                                   false,
		"remember: the home is refused: INVALID_HOME\n":                        false,
	} {
		r.fake.answer(t, "status.local", "", errText, 1)

		_, err := r.cli.LocalStatusOf(t.Context(), r.fake.path(), defaultUser)

		require.Error(t, err)
		assert.Equal(t, older, errors.Is(err, remember.ErrNoLocalStatus), errText)
		runErr, ok := errors.AsType[*remember.RunError](err)
		require.True(t, ok, errText)
		assert.Equal(t, strings.Contains(errText, "unknown flag"), runErr.Outdated, errText)
	}
}

func TestLocalStatusOfIsBounded(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(remember.Options{LocalStatusTimeout: 100 * time.Millisecond}))
	r.fake.sleep(t, "status.local", 5)

	started := time.Now()
	_, err := r.cli.LocalStatusOf(t.Context(), r.fake.path(), defaultUser)

	require.ErrorIs(t, err, context.DeadlineExceeded)
	assert.Less(t, time.Since(started), 4*time.Second)
}

func TestTheToolIsTheOneOfTheAskingUser(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	status := r.cli.Status(identity.WithUser(t.Context(), "usr_ada"))
	assert.Equal(t, tool.Status{
		Name: "remember", Title: "Remember", Installed: true, Version: "v0.2.0", Path: r.fake.path(),
		Account: &tool.Account{Server: "https://100.96.140.41:7444", Name: "ada"},
	}, status)
	assert.Equal(t, []string{"status --json"}, r.fake.lines(t, "calls"), "the tool asks the server, whose answer it shows")

	r.cli.Status(identity.WithUser(t.Context(), defaultUser))
	nobody := r.cli.Status(t.Context())

	assert.Equal(t, []string{filepath.Join(r.dataDir, "remember", "usr_ada"), "unset"}, r.fake.lines(t, "homes"),
		"without a user, remember runs for nobody")
	assert.Equal(t, tool.ProblemNotJoined, nobody.Problem)
	assert.Nil(t, nobody.Account)
}

func TestTheProblemsOfTheToolComeFromTheStatus(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name    string
		out     string
		problem string
		account bool
	}{
		{"not paired", `{"version":"v0.2.0","paired":false,"problem":"NOT_PAIRED"}`, tool.ProblemNotJoined, false},
		{
			"unreachable", `{"version":"v0.2.0","paired":true,"server":"https://h:7444","person":"ada","problem":"UNREACHABLE"}`,
			tool.ProblemUnreachable, true,
		},
		{
			"incompatible", `{"version":"v0.2.0","paired":true,"server":"https://h:7444","person":"ada","problem":"INCOMPATIBLE"}`,
			tool.ProblemIncompatible, true,
		},
		{"credentials refused", `{"version":"v0.2.0","paired":true,"server":"https://h:7444","person":"ada",` +
			`"problem":"CREDENTIALS_REFUSED"}`, "", true},
		{
			"a later problem", `{"version":"v0.3.0","paired":true,"server":"https://h:7444","person":"ada","problem":"LATER"}`,
			tool.ProblemIncompatible, true,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			r := newRig(t)
			r.fake.answer(t, "status", tc.out, "", 0)

			status := r.cli.Status(identity.WithUser(t.Context(), defaultUser))

			assert.True(t, status.Installed)
			assert.Equal(t, tc.problem, status.Problem)
			assert.Equal(t, tc.problem != "", status.Reason != "", "a reason says why it is not used: %q", status.Reason)
			assert.Equal(t, tc.account, status.Account != nil)
		})
	}
}

func TestAServerUnknownIsNamedInNoReason(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "status", `{"version":"v0.2.0","paired":true,"problem":"UNREACHABLE"}`, "", 0)

	status := r.cli.Status(identity.WithUser(t.Context(), defaultUser))

	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Equal(t, "the server of remember does not answer", status.Reason)
	assert.Nil(t, status.Account)
}

func TestAHomeRememberRefusesIsIncompatible(t *testing.T) {
	t.Parallel()
	for _, code := range []string{"INVALID_HOME", "KEY_EXPOSED", "PAIRING_EXPOSED"} {
		r := newRig(t)
		r.fake.answer(t, "status", "", "remember: the home is refused: "+code+"\n", 4)

		status := r.cli.Status(identity.WithUser(t.Context(), "usr_ada"))

		assert.Equal(t, tool.ProblemIncompatible, status.Problem, code)
		home := filepath.Join(r.dataDir, "remember", "usr_ada")
		assert.Equal(t, "remember refuses its home for this user ("+code+"): REMEMBER_HOME="+home+" remember status tells why",
			status.Reason)
	}
	r := newRig(t)
	r.fake.answer(t, "status", "", "remember: INVALID_HOME\n", 4)
	assert.Contains(t, r.cli.Status(identity.WithUser(t.Context(), defaultUser)).Reason, "(INVALID_HOME): remember status tells why")
}

func TestARememberThatPrintsNoStatusIsOutdated(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "status", "Server  https://h:7444\n", "", 0)

	status := r.cli.Status(identity.WithUser(t.Context(), defaultUser))

	assert.Equal(t, tool.ProblemOutdated, status.Problem)
	assert.Contains(t, status.Reason, "update it")
}

func TestARememberWithoutTheFlagsOfItsStatusIsOutdated(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "status", "", "remember: unknown flag: --json\n", 1)

	status := r.cli.Status(identity.WithUser(t.Context(), defaultUser))

	assert.Equal(t, tool.ProblemOutdated, status.Problem)
	_, err := r.cli.StatusOf(t.Context(), r.fake.path(), defaultUser)
	runErr, ok := errors.AsType[*remember.RunError](err)
	require.True(t, ok)
	assert.True(t, runErr.Outdated)
}

func TestARememberThatFailsDoesNotAnswer(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "status", "", "remember: the queue /x cannot be read: QUEUE_LOCKED\n", 1)

	status := r.cli.Status(identity.WithUser(t.Context(), defaultUser))
	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Contains(t, status.Reason, "remember status failed")

	_, err := r.cli.StatusOf(t.Context(), r.fake.path(), defaultUser)
	runErr, ok := errors.AsType[*remember.RunError](err)
	require.True(t, ok)
	assert.Equal(t, 1, runErr.ExitCode)
	assert.Empty(t, runErr.Codes, "QUEUE_LOCKED is no code this package acts on")
	assert.NotContains(t, err.Error(), "/x", "never what remember printed")
}

func TestAStatusThatTakesTooLongIsGivenUp(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(remember.Options{StatusTimeout: 100 * time.Millisecond}))
	r.fake.sleep(t, "status", 5)

	started := time.Now()
	status := r.cli.Status(identity.WithUser(t.Context(), defaultUser))

	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Less(t, time.Since(started), 4*time.Second)
}

func TestRunGivesTheInputAndReadsTheCodesOfAFailure(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "credentials", "{}", "remember: the server is unreachable: UNREACHABLE (dial tcp)\nNOT_A_CODE", 4)

	out, err := r.cli.Run(t.Context(), "usr_ada", remember.Command{
		Args: []string{"credentials", "set", "claude-code"}, Stdin: []byte("sk-ant-key"),
	})

	assert.Equal(t, "{}", string(out))
	runErr, ok := errors.AsType[*remember.RunError](err)
	require.True(t, ok)
	assert.Equal(t, 4, runErr.ExitCode)
	assert.Equal(t, []string{"UNREACHABLE"}, runErr.Codes)
	assert.True(t, runErr.Has("UNREACHABLE"))
	assert.Equal(t, "sk-ant-key", r.fake.input(t, "credentials"))
	assert.Equal(t, []string{"credentials set claude-code"}, r.fake.lines(t, "calls"), "the key never on the command line")
	assert.NotContains(t, err.Error(), "dial tcp")
}

func TestRunOfARememberThatCannotStart(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	require.NoError(t, os.WriteFile(r.fake.path(), []byte("#!/nowhere/sh\n"), 0o700)) //nolint:gosec // an executable

	_, err := r.cli.Run(t.Context(), defaultUser, remember.Command{Args: []string{"status"}})

	runErr, ok := errors.AsType[*remember.RunError](err)
	require.True(t, ok)
	assert.Equal(t, -1, runErr.ExitCode)
	assert.Contains(t, runErr.Error(), "remember failed")
}

func TestJoinGivesTheCodeOnTheInputAndNamesTheMachine(t *testing.T) {
	t.Parallel()
	machines := machinemocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Name: "Studio de Ada"}, nil)
	r := newRig(t, withMachines(machines))

	status, err := r.cli.Join(t.Context(), "usr_ada", "  remember1:c2VjcmV0\n")

	require.NoError(t, err)
	assert.True(t, status.Usable())
	assert.Equal(t, &tool.Account{Server: "https://100.96.140.41:7444", Name: "ada"}, status.Account)
	assert.Equal(t, []string{"join --name Studio de Ada", "status --json"}, r.fake.lines(t, "calls"))
	assert.Equal(t, "remember1:c2VjcmV0\n", r.fake.input(t, "join"))
	home := filepath.Join(r.dataDir, "remember", "usr_ada")
	assert.Equal(t, []string{home, home}, r.fake.lines(t, "homes"))
}

func TestJoinWithoutTheNameOfTheMachineLetsRememberNameIt(t *testing.T) {
	t.Parallel()
	machines := machinemocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(nil, errors.New("the identifier cannot be read"))
	r := newRig(t, withMachines(machines))

	_, err := r.cli.Join(t.Context(), defaultUser, "remember1:c2VjcmV0")

	require.NoError(t, err)
	assert.Equal(t, "join", r.fake.lines(t, "calls")[0])
	assert.Equal(t, "unset", r.fake.lines(t, "homes")[0], "the default user joins the home of a shell")
}

func TestJoinTellsWhyItFailedByItsCodeAlone(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name    string
		errText string
		code    int
		refused string
		is      error
	}{
		{"refused", "remember: PAIRING_REFUSED: the code is wrong, used or expired\n", 2, "PAIRING_REFUSED", tool.ErrRefused},
		{
			"invalid", "remember: INVALID_PAIRING_CODE: a pairing code starts with remember1:\n", 2, "INVALID_PAIRING_CODE",
			tool.ErrRefused,
		},
		{"rate limited", "remember: RATE_LIMITED: try again in a minute\n", 2, "RATE_LIMITED", tool.ErrRefused},
		{"name refused", "remember: the name \"x\": INVALID_ARGUMENT: a machine is named\n", 2, "JOIN_NAME_REFUSED", tool.ErrRefused},
		{"outdated", "remember: unknown flag: --name\n", 1, "", tool.ErrOutdated},
		{"incompatible", "remember: the server serves no API: INCOMPATIBLE_API\n", 1, "", tool.ErrIncompatible},
		{"refused otherwise", "remember: no\n", 2, "JOIN_REFUSED", tool.ErrRefused},
		{"unreachable", "remember: the server at https://h:7444 is unreachable: UNREACHABLE\n", 4, "", tool.ErrUnreachable},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			r := newRig(t)
			r.fake.answer(t, "join", "", tc.errText+"remember1:QUJDX0RFRg\n", tc.code)

			_, err := r.cli.Join(t.Context(), "usr_ada", "remember1:QUJDX0RFRg")

			require.ErrorIs(t, err, tc.is)
			if tc.refused != "" && errors.Is(err, tool.ErrRefused) {
				refused, ok := errors.AsType[*tool.RefusedError](err)
				require.True(t, ok)
				assert.Equal(t, tc.refused, refused.Code)
			}
			assert.NotContains(t, err.Error(), "QUJD", "never the code")
			assert.NotContains(t, err.Error(), "remember1:")
		})
	}
}

func TestJoinTellsAProblemOfTheMachineByItsCode(t *testing.T) {
	t.Parallel()
	for _, code := range []string{"INVALID_HOME", "KEY_EXPOSED", "PAIRING_EXPOSED"} {
		r := newRig(t)
		r.fake.answer(t, "join", "", "remember: the folder /Users/ada/x: "+code+"\n", 4)

		_, err := r.cli.Join(t.Context(), "usr_ada", "remember1:c2VjcmV0")

		require.ErrorIs(t, err, tool.ErrMachine, code)
		problem, ok := errors.AsType[*tool.MachineError](err)
		require.True(t, ok)
		assert.Equal(t, code, problem.Code)
	}
}

func TestTheJoinsOfAUserRunOneAtATime(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.sleep(t, "join", 2)
	first := make(chan error, 1)
	go func() {
		_, err := r.cli.Join(t.Context(), "usr_ada", "remember1:Zmlyc3Q")
		first <- err
	}()
	require.Eventually(t, func() bool { return len(r.fake.lines(t, "calls")) > 0 }, 10*time.Second, 10*time.Millisecond)

	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer cancel()
	_, err := r.cli.Join(ctx, "usr_ada", "remember1:c2Vjb25k")

	require.ErrorIs(t, err, context.DeadlineExceeded)
	assert.Contains(t, err.Error(), "wait for the join of the user under way")
	assert.Equal(t, []string{"join"}, r.fake.lines(t, "calls"), "the second join waited for the first")
	require.NoError(t, <-first)
}

func TestJoinThatFailsOtherwiseSaysItsExitCode(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "join", "", "remember: the folder /home/ada cannot be made\n", 4)

	_, err := r.cli.Join(t.Context(), "usr_ada", "remember1:c2VjcmV0")

	require.ErrorContains(t, err, "exit status 4")
	assert.NotContains(t, err.Error(), "/home/ada", "never what remember printed")
}

func TestJoinOfARememberNotFound(t *testing.T) {
	t.Parallel()
	r := newRig(t, withEnv("PATH=/nowhere"))

	_, err := r.cli.Join(t.Context(), "usr_ada", "remember1:c2VjcmV0")

	require.ErrorIs(t, err, tool.ErrNotInstalled)
}

func TestJoinOfAnUnknownUserFails(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	_, err := r.cli.Join(t.Context(), "../usr_ada", "remember1:c2VjcmV0")

	require.Error(t, err)
	require.NotErrorIs(t, err, tool.ErrRefused)
	assert.Nil(t, r.fake.lines(t, "calls"))
}

func TestJoinIsBounded(t *testing.T) {
	t.Parallel()
	r := newRig(t, withOptions(remember.Options{JoinTimeout: 100 * time.Millisecond}))
	r.fake.sleep(t, "join", 5)

	started := time.Now()
	_, err := r.cli.Join(t.Context(), "usr_ada", "remember1:c2VjcmV0")

	require.ErrorIs(t, err, context.DeadlineExceeded)
	assert.Less(t, time.Since(started), 4*time.Second)
}

func TestModuleWarmsThePluggerAsTheServiceStarts(t *testing.T) {
	t.Parallel()
	f := newFake(t)
	cfg := config.Config{DataDir: t.TempDir()}
	env := environ{"PATH=" + f.dir}
	machines := machinemocks.NewMachineService(t)
	app := fxtest.New(t, remember.Module, tool.Module,
		fx.Supply(cfg, zerolog.Nop(), identity.FixedUser(defaultUser)),
		fx.Supply(fx.Annotate(system.New(), fx.As(new(system.System)))),
		fx.Supply(fx.Annotate(env, fx.As(new(userenv.Environment)))),
		fx.Supply(fx.Annotate(machines, fx.As(new(machine.MachineService)))),
		fx.Supply(fx.Annotate(serverkeymocks.NewOpener(t), fx.As(new(serverkey.Opener)))),
		fx.Supply(fx.Annotate(&people{}, fx.As(new(user.UserRepository)))),
		fx.Supply(fx.Annotate(keys{}, fx.As(new(keystore.KeyStore)))),
		// The first run of the fake takes its time on a busy machine.
		fx.Decorate(func(remember.CLI) remember.CLI {
			return remember.NewWithOptions(system.New(), env, cfg, identity.FixedUser(defaultUser), machines, zerolog.Nop(),
				remember.Options{LocalStatusTimeout: time.Minute, PlugTimeout: time.Minute})
		}),
		fx.Invoke(func(remember.Plugger) {}),
	)
	app.RequireStart()
	defer app.RequireStop()

	require.Eventually(t, func() bool { return slices.Contains(f.runsIn(t, "unset"), "status --json --local") },
		patience, 10*time.Millisecond, "remember is asked for the default user, in the home of their shell, before any start")
}

func TestModuleGivesRememberAsATool(t *testing.T) {
	t.Parallel()
	var (
		cli   remember.CLI
		tools tool.Tools
	)
	app := fxtest.New(t, remember.Module, tool.Module,
		fx.Supply(config.Config{DataDir: t.TempDir()}, zerolog.Nop(), identity.FixedUser(defaultUser)),
		fx.Supply(fx.Annotate(system.New(), fx.As(new(system.System)))),
		fx.Supply(fx.Annotate(environ{"PATH=/nowhere"}, fx.As(new(userenv.Environment)))),
		fx.Supply(fx.Annotate(machinemocks.NewMachineService(t), fx.As(new(machine.MachineService)))),
		fx.Supply(fx.Annotate(serverkeymocks.NewOpener(t), fx.As(new(serverkey.Opener)))),
		fx.Populate(&cli, &tools),
	)
	app.RequireStart()
	defer app.RequireStop()

	assert.Equal(t, "remember", cli.Name())
	statuses := tools.Statuses(t.Context())
	require.Len(t, statuses, 1)
	assert.Equal(t, "remember", statuses[0].Name)
}
