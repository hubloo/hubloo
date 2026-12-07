package remember_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/remember"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// syncLog collects what the plugger logs, from the start and from behind it.
type syncLog struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (l *syncLog) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.Write(p)
}

func (l *syncLog) String() string {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.String()
}

// keys is the key of the service of the tests.
type keys struct{ err error }

func (k keys) Key(context.Context) ([]byte, error) {
	if k.err != nil {
		return nil, k.err
	}
	return bytes.Repeat([]byte{7}, 32), nil
}

// people are the users of the service of a test: the default user, and each other one until the
// test removes them.
type people struct {
	user.UserRepository
	defaultErr error

	mu      sync.Mutex
	removed map[string]bool
}

func (u *people) EnsureDefault(context.Context) (*user.User, error) {
	if u.defaultErr != nil {
		return nil, u.defaultErr
	}
	return &user.User{ID: defaultUser}, nil
}

func (u *people) Get(_ context.Context, id string) (*user.User, error) {
	u.mu.Lock()
	defer u.mu.Unlock()
	if u.removed[id] {
		return nil, user.ErrNotFound
	}
	return &user.User{ID: id}, nil
}

// remove removes the user id, as an admin does.
func (u *people) remove(id string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	if u.removed == nil {
		u.removed = map[string]bool{}
	}
	u.removed[id] = true
}

// gift is a run of remember credentials the fake saw.
type gift struct {
	userID string
	creds  remember.Credentials
	remove bool
}

// shellTimeout is how long the login shell of a fake machine may resolve the environment of the
// agents, as the service gives it.
const shellTimeout = 5 * time.Second

// fakeCLI is the remember of a machine the test plays: what its status and its plug tell, how long
// they take, and what it was given. Its executable is a file of the test, whose stamp the test
// changes as an update of remember does.
type fakeCLI struct {
	remember.CLI
	path string

	mu      sync.Mutex
	missing bool
	// resolved is closed once the login shell resolved the environment of the agents, which Find
	// waits for, within shellTimeout, and FindNow does not.
	resolved chan struct{}
	finds    int
	// status is what remember tells of the home, from the home alone or asking the server.
	status remember.Status
	// localFn runs as remember reads the home, before its local status answers.
	localFn func(ctx context.Context) error
	// noLocal plays a remember older than its local status.
	noLocal bool
	// serverWait is how long the full status waits for the server, which then does not answer:
	// none, the server answers.
	serverWait time.Duration
	plug       remember.Plug
	plugErr    error
	// giveFn runs as remember gives the server the credentials, before it is done.
	giveFn  func(ctx context.Context)
	giveErr error
	locals  int
	fulls   int
	plugs   int
	// claudeConfigs are the folders of the settings of Claude Code each plug was asked with.
	claudeConfigs []string
	// ran are the executables each status and plug ran.
	ran   []string
	gifts []gift
	// gave receives each gift, failed or not.
	gave chan gift
}

func newFakeCLI(t *testing.T) *fakeCLI {
	t.Helper()
	path := filepath.Join(t.TempDir(), "remember")
	require.NoError(t, os.WriteFile(path, []byte("v1"), 0o700)) //nolint:gosec // an executable of the test
	resolved := make(chan struct{})
	close(resolved)
	return &fakeCLI{
		path:     path,
		resolved: resolved,
		status:   remember.Status{Paired: true, Server: "https://memory.example.com:7444", Person: "ada"},
		// The server of the user is far, and does not answer: remember status gives it 3 seconds.
		serverWait: 3 * time.Second,
		plug: remember.Plug{
			Hooks:      []byte(`{"SessionStart":[{"hooks":[{"type":"command","command":"/go/bin/remember hook session-start"}]}]}`),
			MCPServers: []byte(`{"remember":{"type":"stdio","command":"/go/bin/remember","args":["mcp"]}}`),
			Env:        map[string]string{"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", remember.HomeVariable: "/elsewhere"},
		},
		gave: make(chan gift, 64),
	}
}

func (f *fakeCLI) Find(ctx context.Context) (string, bool) {
	f.mu.Lock()
	f.finds++
	resolved := f.resolved
	f.mu.Unlock()
	select {
	case <-resolved:
	case <-ctx.Done():
	case <-time.After(shellTimeout):
	}
	return f.FindNow(ctx)
}

func (f *fakeCLI) FindNow(context.Context) (string, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.path, !f.missing
}

func (f *fakeCLI) Home(_ context.Context, userID string) (remember.Home, error) {
	switch userID {
	case defaultUser:
		return remember.Home{}, nil
	case "":
		return remember.Home{}, errors.New("no user")
	}
	return remember.Home{Dir: "/data/remember/" + userID}, nil
}

func (f *fakeCLI) LocalStatusOf(ctx context.Context, path, _ string) (remember.Status, error) {
	f.mu.Lock()
	f.locals++
	f.ran = append(f.ran, path)
	status, localFn, noLocal := f.status, f.localFn, f.noLocal
	f.mu.Unlock()
	if noLocal {
		return remember.Status{}, fmt.Errorf("%w: %w", remember.ErrNoLocalStatus,
			&remember.RunError{ExitCode: 1, Outdated: true, UnknownFlags: []string{"--local"}})
	}
	if localFn != nil {
		if err := localFn(ctx); err != nil {
			return remember.Status{}, err
		}
	}
	return status, nil
}

func (f *fakeCLI) StatusOf(ctx context.Context, path, _ string) (remember.Status, error) {
	f.mu.Lock()
	f.fulls++
	f.ran = append(f.ran, path)
	status, wait := f.status, f.serverWait
	f.mu.Unlock()
	if wait == 0 {
		status.Answers = true
		return status, nil
	}
	select {
	case <-time.After(wait):
	case <-ctx.Done():
		return remember.Status{}, ctx.Err()
	}
	if status.Paired {
		status.Problem = remember.ProblemUnreachable
	}
	return status, nil
}

func (f *fakeCLI) Plug(_ context.Context, path, _, claudeConfigDir string) (remember.Plug, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.plugs++
	f.ran = append(f.ran, path)
	f.claudeConfigs = append(f.claudeConfigs, claudeConfigDir)
	return f.plug, f.plugErr
}

// programs are the executables each status and plug ran.
func (f *fakeCLI) programs() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.ran...)
}

func (f *fakeCLI) configs() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.claudeConfigs...)
}

func (f *fakeCLI) SetCredentials(ctx context.Context, userID string, creds remember.Credentials) (bool, error) {
	return true, f.record(ctx, gift{userID: userID, creds: creds})
}

func (f *fakeCLI) RemoveCredentials(ctx context.Context, userID string) error {
	return f.record(ctx, gift{userID: userID, remove: true})
}

func (f *fakeCLI) record(ctx context.Context, g gift) error {
	f.mu.Lock()
	giveFn := f.giveFn
	f.mu.Unlock()
	if giveFn != nil {
		giveFn(ctx)
	}
	f.mu.Lock()
	f.gifts = append(f.gifts, g)
	err := f.giveErr
	f.mu.Unlock()
	f.gave <- g
	return err
}

func (f *fakeCLI) set(change func(f *fakeCLI)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	change(f)
}

// counts are the looks at the home, from the home alone, and the plugs remember was asked.
func (f *fakeCLI) counts() (looks, plugs int) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.locals, f.plugs
}

// asked counts the full statuses remember was asked, which wait for the server.
func (f *fakeCLI) asked() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.fulls
}

// found counts the looks for remember that waited for the environment of the agents.
func (f *fakeCLI) found() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.finds
}

func (f *fakeCLI) given() []gift {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]gift(nil), f.gifts...)
}

// update puts a new executable of remember in the place of the old one at once, as an installer
// that renames a new copy over it does.
func (f *fakeCLI) update(t *testing.T) {
	t.Helper()
	next := f.path + ".next"
	require.NoError(t, os.WriteFile(next, []byte("v2, longer"), 0o700)) //nolint:gosec // an executable of the test
	require.NoError(t, os.Rename(next, f.path))
}

// next waits for the next gift.
func (f *fakeCLI) next(t *testing.T) gift {
	t.Helper()
	select {
	case g := <-f.gave:
		return g
	case <-time.After(5 * time.Second):
		require.FailNow(t, "remember was given nothing")
		return gift{}
	}
}

// clock is a clock the test moves.
type clock struct {
	mu  sync.Mutex
	now time.Time
}

func (c *clock) Now() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *clock) add(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

func newPlugger(t *testing.T, cli remember.CLI, opts remember.PluggerOptions, log *syncLog) remember.Plugger {
	t.Helper()
	logger := zerolog.Nop()
	if log != nil {
		logger = zerolog.New(log)
	}
	p := remember.NewPluggerWithOptions(cli, system.New(), keys{}, logger, opts)
	t.Cleanup(p.Close)
	return p
}

// session are the variables of a session with a key.
var session = map[string]string{remember.APIKeyVariable: apiKey, remember.BaseURLVariable: "https://gateway"}

// adaHome is the home of remember of the user of the tests who is not the default one.
var adaHome = map[string]string{remember.HomeVariable: "/data/remember/usr_ada"}

// turnedOff is what an agent whose user has no home gets: Remember turned off.
var turnedOff = remember.Plugged{Env: map[string]string{remember.HomeVariable: "unavailable", remember.InternalVariable: "1"}}

// start plugs Remember into a session of userID with the variables env.
func start(ctx context.Context, p remember.Plugger, userID string, env map[string]string) remember.Plugged {
	return p.ClaudeCode(ctx, remember.Session{UserID: userID, Env: env})
}

func TestThePluggerPlugsRememberIntoTheSessionsOfAUserWhoJoinedIt(t *testing.T) {
	cli := newFakeCLI(t)
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	plugged := start(t.Context(), p, "usr_ada", session)

	assert.Equal(t, map[string]string{
		"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", remember.HomeVariable: "/data/remember/usr_ada",
	}, plugged.Env, "the service decides the home")
	assert.JSONEq(t, string(cli.plug.Hooks), string(plugged.Hooks))
	assert.JSONEq(t, string(cli.plug.MCPServers), string(plugged.MCPServers))
	assert.Equal(t, gift{userID: "usr_ada", creds: remember.Credentials{APIKey: apiKey, BaseURL: "https://gateway"}}, cli.next(t))

	again := start(t.Context(), p, defaultUser, nil)

	assert.Equal(t, map[string]string{"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"}, again.Env, "the default user keeps the home of a shell")
	assert.Equal(t, gift{userID: defaultUser, remove: true}, cli.next(t), "a session without a key takes the credentials back")
}

func TestThePluggerPlugsAUserWhoseServerDoesNotAnswerWithinTheWait(t *testing.T) {
	cli := newFakeCLI(t)
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	began := time.Now()
	plugged := start(t.Context(), p, "usr_ada", session)

	assert.Less(t, time.Since(began), remember.DefaultWait)
	assert.NotNil(t, plugged.Hooks, "whether the user joined needs nothing of their server, which the hooks bear without")
	assert.Equal(t, "/data/remember/usr_ada", plugged.Env[remember.HomeVariable])
	looks, plugs := cli.counts()
	assert.Equal(t, 1, looks)
	assert.Equal(t, 1, plugs)
	assert.Zero(t, cli.asked(), "the server is never asked")
}

func TestThePluggerNeverWaitsForTheLoginShell(t *testing.T) {
	cli := newFakeCLI(t)
	cli.resolved = make(chan struct{})
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	began := time.Now()
	plugged := start(t.Context(), p, "usr_ada", session)

	assert.Less(t, time.Since(began), remember.DefaultWait, "remember is found in the environment known now")
	assert.NotNil(t, plugged.Hooks)
	assert.Zero(t, cli.found())
}

// plugOut is what remember plug claude-code --json prints.
const plugOut = `{"present":false,"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"remember hook session-start"}]}]},` +
	`"mcp_servers":{"remember":{"type":"stdio","command":"remember","args":["mcp"]}},"env":{"CLAUDE_CODE_DISABLE_AUTO_MEMORY":"1"}}`

func TestThePluggerOfRememberReadsTheHomeAloneAndNeverWaitsForTheLoginShell(t *testing.T) {
	r := newRig(t, withSlowShell(), withOptions(remember.Options{LocalStatusTimeout: patience, PlugTimeout: patience}))
	r.fake.answer(t, "plug", plugOut, "", 0)
	// The server of the user does not answer: remember status waits for it past its time.
	r.fake.sleep(t, "status", 60)
	// The start waits as long as a busy machine runs remember: a run that waits for the server or
	// the login shell fails all the same.
	p := newPlugger(t, r.cli, remember.PluggerOptions{Wait: 2 * patience}, nil)
	ctx, cancel := context.WithTimeout(t.Context(), patience)
	defer cancel()

	plugged := start(ctx, p, "usr_ada", nil)

	require.NotNil(t, plugged.Hooks)
	assert.NotNil(t, plugged.MCPServers)
	calls := r.fake.lines(t, "calls")
	require.GreaterOrEqual(t, len(calls), 2)
	assert.Equal(t, []string{"status --json --local", "plug claude-code --json"}, calls[:2])
	assert.NotContains(t, calls, "status --json", "the server is never asked")
}

func TestThePluggerOfAnOlderRememberAsksItsFullStatus(t *testing.T) {
	r := newRig(t, withOptions(remember.Options{LocalStatusTimeout: patience, StatusTimeout: patience, PlugTimeout: patience}))
	r.fake.answer(t, "plug", plugOut, "", 0)
	r.fake.answer(t, "status.local", "", "Error: unknown flag: --local\n", 1)
	p := newPlugger(t, r.cli, remember.PluggerOptions{Wait: 2 * patience}, nil)

	plugged := start(t.Context(), p, defaultUser, nil)

	require.NotNil(t, plugged.Hooks)
	calls := r.fake.lines(t, "calls")
	require.GreaterOrEqual(t, len(calls), 3)
	assert.Equal(t, []string{"status --json --local", "status --json", "plug claude-code --json"}, calls[:3])
}

func TestThePluggerAsksTheFullStatusOfARememberOlderThanItsLocalStatus(t *testing.T) {
	cli := newFakeCLI(t)
	cli.noLocal, cli.serverWait = true, 0
	now := &clock{now: time.Unix(1_800_000_000, 0)}
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{Now: now.Now}, &log)

	plugged := start(t.Context(), p, "usr_ada", session)

	assert.NotNil(t, plugged.Hooks, "an older remember is plugged as it was")
	assert.Equal(t, 1, cli.asked())
	assert.Equal(t, []string{cli.path, cli.path, cli.path}, cli.programs(),
		"the remember found runs, which what it tells is kept against")
	now.add(time.Minute)
	start(t.Context(), p, "usr_ada", session)
	require.Eventually(t, func() bool { return cli.asked() == 2 }, 5*time.Second, time.Millisecond)
	looks, _ := cli.counts()
	assert.Equal(t, 1, looks, "a remember without its local status is not asked it again")

	cli.update(t)
	updated := start(t.Context(), p, "usr_ada", session)

	assert.NotNil(t, updated.Hooks)
	looks, _ = cli.counts()
	assert.Equal(t, 2, looks, "a remember updated is asked its local status again")
	assert.Equal(t, 3, cli.asked())
	assert.Contains(t, log.String(), `"code":"REMEMBER_NO_LOCAL_STATUS"`)
}

func TestAStartNeverWaitsForTheCredentials(t *testing.T) {
	cli := newFakeCLI(t)
	release := make(chan struct{})
	cli.giveFn = func(ctx context.Context) {
		select {
		case <-release:
		case <-ctx.Done():
		}
	}
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	began := time.Now()
	plugged := start(t.Context(), p, "usr_ada", session)

	assert.Less(t, time.Since(began), remember.DefaultWait, "the credentials go to the server behind the start")
	assert.NotNil(t, plugged.Hooks)
	close(release)
	assert.Equal(t, "usr_ada", cli.next(t).userID)
}

func TestThePluggerWarmsTheDefaultUserOnceTheEnvironmentIsResolved(t *testing.T) {
	cli := newFakeCLI(t)
	cli.resolved = make(chan struct{})
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	p.Warm(&people{})

	require.Eventually(t, func() bool { return cli.found() == 1 }, 5*time.Second, time.Millisecond)
	looks, _ := cli.counts()
	assert.Zero(t, looks, "the warm waits for the environment of the agents")
	close(cli.resolved)
	require.Eventually(t, func() bool { looks, plugs := cli.counts(); return looks == 1 && plugs == 1 },
		5*time.Second, time.Millisecond)
	cli.set(func(f *fakeCLI) { f.localFn = func(ctx context.Context) error { <-ctx.Done(); return ctx.Err() } })

	began := time.Now()
	plugged := start(t.Context(), p, defaultUser, session)

	assert.Less(t, time.Since(began), remember.DefaultWait)
	assert.NotNil(t, plugged.Hooks, "the first start takes what remember told as the service started")
}

func TestThePluggerWarmsNobodyWithoutTheDefaultUser(t *testing.T) {
	cli := newFakeCLI(t)
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

	p.Warm(&people{defaultErr: errors.New("the database is closed")})

	require.Eventually(t, func() bool { return strings.Contains(log.String(), "the database is closed") }, 5*time.Second, time.Millisecond)
	p.Close()
	looks, _ := cli.counts()
	assert.Zero(t, looks)
}

func TestThePluggerAsksAnUpdatedRememberAgainBeforeTheNextStart(t *testing.T) {
	cli := newFakeCLI(t)
	p := newPlugger(t, cli, remember.PluggerOptions{WatchEvery: time.Millisecond}, nil)
	start(t.Context(), p, "usr_ada", nil)
	p.Warm(&people{})
	require.Eventually(t, func() bool { looks, _ := cli.counts(); return looks == 2 }, 5*time.Second, time.Millisecond)

	cli.set(func(f *fakeCLI) { f.plug.Present = true })
	cli.update(t)

	require.Eventually(t, func() bool { looks, plugs := cli.counts(); return looks == 4 && plugs == 4 },
		5*time.Second, time.Millisecond, "each user who joined is asked again, without a start")
	cli.set(func(f *fakeCLI) { f.localFn = func(ctx context.Context) error { <-ctx.Done(); return ctx.Err() } })
	began := time.Now()
	updated := start(t.Context(), p, "usr_ada", nil)
	again := start(t.Context(), p, defaultUser, nil)

	assert.Less(t, time.Since(began), remember.DefaultWait)
	assert.Nil(t, updated.Hooks, "what the remember updated told")
	assert.Equal(t, "1", updated.Env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"])
	assert.Equal(t, "1", again.Env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"])
	assert.Nil(t, again.Hooks)
}

func TestThePluggerForgetsARemovedUserWithoutTouchingTheirHome(t *testing.T) {
	r := newRig(t)
	r.fake.answer(t, "plug", plugOut, "", 0)
	p := newPlugger(t, r.cli, remember.PluggerOptions{Wait: 2 * patience, WatchEvery: time.Millisecond}, nil)
	users := &people{}
	require.NotNil(t, start(t.Context(), p, "usr_ada", nil).Hooks)
	p.Warm(users)
	// The default user keeps the home of the shell: remember runs for them without REMEMBER_HOME.
	defaultRuns := func() int { return len(r.fake.runsIn(t, "unset")) }
	require.Eventually(t, func() bool { return defaultRuns() == 2 }, patience, time.Millisecond)
	home := filepath.Join(r.dataDir, "remember", "usr_ada")
	require.NoError(t, os.Chmod(home, 0o750)) //nolint:gosec // the mode under test
	users.remove("usr_ada")

	// Each update of remember is asked again for the default user, and never for the user removed.
	for updates := 1; updates <= 2; updates++ {
		r.fake.update(t)
		require.Eventually(t, func() bool { return defaultRuns() == 2+2*updates }, patience, time.Millisecond)
	}

	var asked []string
	for _, args := range r.fake.runsIn(t, home) {
		// The credentials go behind the start.
		if !strings.HasPrefix(args, "credentials ") {
			asked = append(asked, args)
		}
	}
	assert.Equal(t, []string{"status --json --local", "plug claude-code --json"}, asked, "the start alone asked remember")
	info, err := os.Stat(home)
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o750), info.Mode().Perm(), "the home of a user removed stays as it is")
}

func TestThePluggerAsksAnUpdatedRememberAgainWithoutTheServers(t *testing.T) {
	cli := newFakeCLI(t)
	cli.noLocal = true
	cli.serverWait = 0
	p := newPlugger(t, cli, remember.PluggerOptions{WatchEvery: time.Millisecond}, nil)
	start(t.Context(), p, "usr_ada", nil)
	p.Warm(&people{})
	require.Eventually(t, func() bool { _, plugs := cli.counts(); return cli.asked() == 2 && plugs == 2 },
		5*time.Second, time.Millisecond, "a start, and the warm, ask the server of a remember older than its local status")

	cli.update(t)

	require.Eventually(t, func() bool { looks, _ := cli.counts(); return looks >= 2 }, 5*time.Second, time.Millisecond,
		"the remember updated is asked again")
	assert.Never(t, func() bool { return cli.asked() > 2 }, 100*time.Millisecond, time.Millisecond,
		"the remember updated is never asked the server of a user")
	_, plugs := cli.counts()
	assert.Equal(t, 2, plugs, "nothing is plugged from a status the remember updated did not tell")
	start(t.Context(), p, "usr_ada", nil)
	assert.Equal(t, 3, cli.asked(), "the next start of the user asks their server")
}

func TestThePluggerAddsNoHookNorServerWhenTheSettingsOfClaudeCodeHoldThem(t *testing.T) {
	cli := newFakeCLI(t)
	cli.plug.Present = true
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	plugged := start(t.Context(), p, "usr_ada", nil)

	assert.Equal(t, map[string]string{
		"CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", remember.HomeVariable: "/data/remember/usr_ada",
	}, plugged.Env)
	assert.Nil(t, plugged.Hooks)
	assert.Nil(t, plugged.MCPServers)
}

func TestThePluggerAsksRememberWithTheFolderOfTheSettingsOfTheSession(t *testing.T) {
	cli := newFakeCLI(t)
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	start(t.Context(), p, "usr_ada", nil)
	start(t.Context(), p, "usr_ada", map[string]string{remember.ClaudeConfigVariable: "/work/.claude-work"})
	start(t.Context(), p, "usr_ada", map[string]string{remember.ClaudeConfigVariable: "/work/.claude-work"})

	assert.Equal(t, []string{"", "/work/.claude-work"}, cli.configs(), "each folder of settings is asked once")
}

func TestThePluggerKeepsAnotherUserToTheirHomeWhateverRememberTells(t *testing.T) {
	cli := newFakeCLI(t)
	cli.missing = true
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	assert.Equal(t, remember.Plugged{Env: adaHome}, start(t.Context(), p, "usr_ada", session),
		"the hooks the settings of the account may hold write into the home of the user")
	assert.Equal(t, remember.Plugged{}, start(t.Context(), p, defaultUser, session))
	looks, _ := cli.counts()
	assert.Zero(t, looks, "remember is not run when it is not there")

	cli.set(func(f *fakeCLI) { f.missing, f.status = false, remember.Status{Problem: remember.ProblemNotPaired} })
	assert.Equal(t, remember.Plugged{Env: adaHome}, start(t.Context(), p, "usr_ada", session))
	assert.Equal(t, turnedOff, start(t.Context(), p, "", session), "a user without a home")

	cli.set(func(f *fakeCLI) { f.status = remember.Status{Paired: true} })
	plugged := start(t.Context(), p, "usr_ada", session)

	assert.NotNil(t, plugged.Hooks, "a user who just joined is plugged at the next start")
	looks, plugs := cli.counts()
	assert.Equal(t, 2, looks, "what a user who did not join tells is asked again at each start")
	assert.Equal(t, 1, plugs)
	assert.Equal(t, "usr_ada", cli.next(t).userID)
	assert.Len(t, cli.given(), 1, "only the user who joined gives credentials")
}

func TestThePluggerTurnsRememberOffForAUserWithoutAHome(t *testing.T) {
	cli := newFakeCLI(t)
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

	assert.Equal(t, turnedOff, start(t.Context(), p, "", session),
		"the hooks the settings of the account may hold write into no home")
	assert.Equal(t, turnedOff, p.ClaudeCode(t.Context(), remember.Session{Env: session, Aside: true}))
	p.Close()
	looks, _ := cli.counts()
	assert.Zero(t, looks)
	assert.Empty(t, cli.given())
	assert.Contains(t, log.String(), `"code":"REMEMBER_NO_HOME"`)
}

func TestThePluggerKeepsAnAgentAsideToTheHomeOfItsUser(t *testing.T) {
	cli := newFakeCLI(t)
	p := newPlugger(t, cli, remember.PluggerOptions{}, nil)

	aside := p.ClaudeCode(t.Context(), remember.Session{UserID: "usr_ada", Env: session, Aside: true})

	assert.Equal(t, remember.Plugged{Env: adaHome}, aside)
	looks, _ := cli.counts()
	assert.Zero(t, looks)
	p.Close()
	assert.Empty(t, cli.given())
}

func TestThePluggerPlugsNothingIntoAClaudeOlderThanTheHooksNeed(t *testing.T) {
	cli := newFakeCLI(t)
	cli.plug.MinClaudeCode = "2.1.118"
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

	for version, plugs := range map[string]bool{"2.1.117": false, "2.1.118": true, "2.2.0": true, "": true, "next": false} {
		plugged := p.ClaudeCode(t.Context(), remember.Session{UserID: "usr_ada", ClaudeVersion: version})

		assert.Equal(t, plugs, plugged.Hooks != nil, version)
		assert.Equal(t, "/data/remember/usr_ada", plugged.Env[remember.HomeVariable], version)
	}
	p.Close()
	assert.Contains(t, log.String(), `"code":"CLAUDE_TOO_OLD"`)
	assert.Contains(t, log.String(), `"code":"VERSION_UNREADABLE"`)
	assert.Len(t, cli.given(), 1, "the credentials go to the server all the same")
}

func TestThePluggerKeepsWhatRememberToldUntilItsExecutableChanges(t *testing.T) {
	cli := newFakeCLI(t)
	now := &clock{now: time.Unix(1_800_000_000, 0)}
	p := newPlugger(t, cli, remember.PluggerOptions{Now: now.Now}, nil)

	first := start(t.Context(), p, "usr_ada", nil)
	now.add(time.Second)
	start(t.Context(), p, "usr_ada", nil)
	looks, plugs := cli.counts()
	assert.Equal(t, 1, looks)
	assert.Equal(t, 1, plugs)

	cli.set(func(f *fakeCLI) { f.plug.Present = true })
	cli.update(t)
	updated := start(t.Context(), p, "usr_ada", nil)

	assert.NotNil(t, first.Hooks)
	assert.Nil(t, updated.Hooks, "the remember updated is asked again")
	looks, plugs = cli.counts()
	assert.Equal(t, 2, looks)
	assert.Equal(t, 2, plugs)
}

func TestThePluggerAsksAgainBehindAStartOnceWhatItKnowsIsOld(t *testing.T) {
	cli := newFakeCLI(t)
	now := &clock{now: time.Unix(1_800_000_000, 0)}
	p := newPlugger(t, cli, remember.PluggerOptions{Now: now.Now, RefreshAfter: time.Minute}, nil)
	start(t.Context(), p, "usr_ada", nil)
	release := make(chan struct{})
	cli.set(func(f *fakeCLI) {
		f.plug.Present = true
		f.localFn = func(context.Context) error { <-release; return nil }
	})
	now.add(time.Minute)

	stale := start(t.Context(), p, "usr_ada", nil)

	assert.NotNil(t, stale.Hooks, "the start does not wait for remember")
	close(release)
	require.Eventually(t, func() bool {
		return start(t.Context(), p, "usr_ada", nil).Hooks == nil
	}, 5*time.Second, time.Millisecond)

	cli.set(func(f *fakeCLI) { f.status = remember.Status{Problem: remember.ProblemNotPaired}; f.localFn = nil })
	now.add(time.Minute)
	start(t.Context(), p, "usr_ada", nil)
	require.Eventually(t, func() bool {
		return start(t.Context(), p, "usr_ada", nil).Env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == ""
	}, 5*time.Second, time.Millisecond, "a user who left is no longer plugged")
}

func TestThePluggerKeepsWhatRememberToldWhenItFailsToTellAgain(t *testing.T) {
	cli := newFakeCLI(t)
	now := &clock{now: time.Unix(1_800_000_000, 0)}
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{Now: now.Now}, &log)
	start(t.Context(), p, "usr_ada", nil)
	cli.set(func(f *fakeCLI) {
		f.localFn = func(context.Context) error { return &remember.RunError{ExitCode: 1, Codes: []string{"UNAVAILABLE"}} }
	})
	now.add(time.Hour)

	start(t.Context(), p, "usr_ada", nil)
	require.Eventually(t, func() bool { s, _ := cli.counts(); return s == 2 }, 5*time.Second, time.Millisecond)
	kept := start(t.Context(), p, "usr_ada", nil)
	p.Close()

	assert.NotNil(t, kept.Hooks)
	looks, _ := cli.counts()
	assert.Equal(t, 2, looks, "remember is asked again a while later, not at each start")
	assert.Contains(t, log.String(), `"code":"UNAVAILABLE"`)
	assert.Equal(t, remember.Plugged{Env: adaHome}, start(t.Context(), p, "usr_ada", nil),
		"a closed plugger keeps another user to their home alone")
}

func TestThePluggerKeepsWhatRememberPluggedWhenItFailsToPlugAgain(t *testing.T) {
	cli := newFakeCLI(t)
	now := &clock{now: time.Unix(1_800_000_000, 0)}
	p := newPlugger(t, cli, remember.PluggerOptions{Now: now.Now}, nil)
	start(t.Context(), p, "usr_ada", nil)
	cli.set(func(f *fakeCLI) { f.plugErr = &remember.RunError{ExitCode: 2} })

	// Each start a minute later asks again behind it, once the look before ended: a third status
	// tells that the second look, whose plug failed, is kept.
	require.Eventually(t, func() bool {
		now.add(time.Minute)
		start(t.Context(), p, "usr_ada", nil)
		looks, _ := cli.counts()
		return looks >= 3
	}, 5*time.Second, time.Millisecond)
	kept := start(t.Context(), p, "usr_ada", nil)

	assert.NotNil(t, kept.Hooks, "the plug of the same remember is kept")
}

func TestThePluggerStartsASessionWithoutRememberWhenItDoesNotTellInTime(t *testing.T) {
	cli := newFakeCLI(t)
	release := make(chan struct{})
	cli.localFn = func(context.Context) error { <-release; return nil }
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{Wait: 10 * time.Millisecond}, &log)

	late := start(t.Context(), p, defaultUser, session)

	assert.Equal(t, remember.Plugged{}, late)
	assert.Contains(t, log.String(), "remember did not tell in time")
	close(release)
	require.Eventually(t, func() bool {
		return start(t.Context(), p, defaultUser, session).Hooks != nil
	}, 5*time.Second, time.Millisecond, "the next start takes what remember told meanwhile")
	looks, _ := cli.counts()
	assert.Equal(t, 1, looks, "the starts wait for the one look under way")
}

func TestThePluggerStopsWaitingAsTheStartIsCancelled(t *testing.T) {
	cli := newFakeCLI(t)
	cli.localFn = func(ctx context.Context) error { <-ctx.Done(); return ctx.Err() }
	p := newPlugger(t, cli, remember.PluggerOptions{Wait: time.Hour}, nil)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	assert.Equal(t, remember.Plugged{}, start(ctx, p, defaultUser, nil))
	p.Close()
}

func TestThePluggerPlugsNothingButGivesTheCredentialsWhenRememberCannotPlug(t *testing.T) {
	cli := newFakeCLI(t)
	cli.plugErr = &remember.RunError{ExitCode: 2}
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

	plugged := start(t.Context(), p, "usr_ada", session)

	assert.Equal(t, remember.Plugged{Env: adaHome}, plugged)
	assert.Equal(t, "usr_ada", cli.next(t).userID)
	assert.Contains(t, log.String(), `"code":"REMEMBER_FAILED"`)
}

func TestThePluggerTellsARememberTooOldToPlug(t *testing.T) {
	cli := newFakeCLI(t)
	cli.plugErr = &remember.RunError{ExitCode: 1, Outdated: true}
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

	assert.Equal(t, remember.Plugged{}, start(t.Context(), p, defaultUser, session))
	assert.Contains(t, log.String(), `"code":"REMEMBER_OUTDATED"`)
}

func TestThePluggerGivesTheCredentialsOnlyWhenTheyChange(t *testing.T) {
	cli := newFakeCLI(t)
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

	start(t.Context(), p, "usr_ada", session)
	cli.next(t)
	start(t.Context(), p, "usr_ada", session)
	start(t.Context(), p, "usr_ada", map[string]string{remember.APIKeyVariable: apiKey})
	moved := cli.next(t)
	start(t.Context(), p, defaultUser, session)
	other := cli.next(t)
	p.Close()

	assert.Equal(t, remember.Credentials{APIKey: apiKey}, moved.creds, "a new address is given again")
	assert.Equal(t, defaultUser, other.userID, "each user gives their own")
	assert.Len(t, cli.given(), 3)
	assert.NotContains(t, log.String(), apiKey)
}

func TestThePluggerGivesTheCredentialsAgainAfterAFailure(t *testing.T) {
	cli := newFakeCLI(t)
	cli.giveErr = &remember.RunError{ExitCode: 1, Codes: []string{"UNREACHABLE"}}
	var log syncLog
	p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

	start(t.Context(), p, "usr_ada", session)
	cli.next(t)
	require.Eventually(t, func() bool { return strings.Contains(log.String(), "UNREACHABLE") }, 5*time.Second, time.Millisecond)
	cli.set(func(f *fakeCLI) { f.giveErr = nil })
	start(t.Context(), p, "usr_ada", session)
	cli.next(t)
	start(t.Context(), p, "usr_ada", session)
	p.Close()

	assert.Len(t, cli.given(), 2)
	assert.NotContains(t, log.String(), apiKey)
	assert.NotContains(t, log.String(), "gateway")
}

func TestThePluggerGivesTheCredentialsAgainToAnotherAccount(t *testing.T) {
	cli := newFakeCLI(t)
	now := &clock{now: time.Unix(1_800_000_000, 0)}
	p := newPlugger(t, cli, remember.PluggerOptions{Now: now.Now}, nil)
	start(t.Context(), p, "usr_ada", session)
	cli.next(t)
	// The start a minute later asks remember again behind it; the starts after it take what it told.
	givenAfterAMinute := func(count int) func() bool {
		now.add(time.Minute)
		return func() bool {
			start(t.Context(), p, "usr_ada", session)
			return len(cli.given()) == count
		}
	}

	cli.set(func(f *fakeCLI) { f.status.Server = "https://memory.other.example.com:7444" })
	require.Eventually(t, givenAfterAMinute(2), 5*time.Second, time.Millisecond,
		"a user who joined another server gives it the credentials")
	cli.set(func(f *fakeCLI) { f.status.Person = "ada.lovelace" })
	require.Eventually(t, givenAfterAMinute(3), 5*time.Second, time.Millisecond,
		"a user the server knows by another name gives them again")
	start(t.Context(), p, "usr_ada", session)
	p.Close()

	assert.Len(t, cli.given(), 3)
}

func TestThePluggerAsksNoMoreARememberThatRefusedTheCredentialsForGood(t *testing.T) {
	for name, refusal := range map[string]*remember.RunError{
		"too old":            {ExitCode: 1, Outdated: true},
		"a base URL refused": {ExitCode: 1, Codes: []string{"BASE_URL_IN_CLEAR"}},
	} {
		t.Run(name, func(t *testing.T) {
			cli := newFakeCLI(t)
			cli.giveErr = refusal
			var log syncLog
			p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

			start(t.Context(), p, "usr_ada", session)
			cli.next(t)
			start(t.Context(), p, "usr_ada", session)
			start(t.Context(), p, "usr_ada", map[string]string{remember.APIKeyVariable: apiKey})
			changed := cli.next(t)
			cli.update(t)
			start(t.Context(), p, "usr_ada", map[string]string{remember.APIKeyVariable: apiKey})
			updated := cli.next(t)
			p.Close()

			assert.Equal(t, remember.Credentials{APIKey: apiKey}, changed.creds, "credentials that change are given again")
			assert.Equal(t, remember.Credentials{APIKey: apiKey}, updated.creds, "a remember updated is asked again")
			assert.Len(t, cli.given(), 3)
		})
	}
}

func TestThePluggerKeepsOffTheCommandLineABaseURLThatMayCarryASecret(t *testing.T) {
	for url, code := range map[string]string{
		"https://user:hunter2@gateway.example.com": "BASE_URL_WITH_USER_INFO",
		"https://gateway.example.com/?hunter2=1":   "BASE_URL_WITH_QUERY",
		"https://gateway.example.com/%zz-hunter2":  "BASE_URL_INVALID",
	} {
		cli := newFakeCLI(t)
		var log syncLog
		p := newPlugger(t, cli, remember.PluggerOptions{}, &log)

		plugged := start(t.Context(), p, "usr_ada", map[string]string{remember.APIKeyVariable: apiKey, remember.BaseURLVariable: url})
		start(t.Context(), p, "usr_ada", map[string]string{remember.APIKeyVariable: apiKey, remember.BaseURLVariable: url})
		p.Close()

		assert.NotNil(t, plugged.Hooks, "the session is plugged all the same")
		assert.Empty(t, cli.given(), url)
		assert.Equal(t, 1, strings.Count(log.String(), `"code":"`+code+`"`), "logged once: %s", url)
		assert.NotContains(t, log.String(), "hunter2")
	}
}

func TestThePluggerGivesNoCredentialsWithoutTheKeyOfTheService(t *testing.T) {
	cli := newFakeCLI(t)
	var log syncLog
	p := remember.NewPluggerWithOptions(cli, system.New(), keys{err: errors.New("KEY_EXPOSED")}, zerolog.New(&log), remember.PluggerOptions{})

	plugged := start(t.Context(), p, "usr_ada", session)
	p.Close()

	assert.NotNil(t, plugged.Hooks, "the session is plugged all the same")
	assert.Empty(t, cli.given())
	assert.Contains(t, log.String(), `"code":"SERVICE_KEY_UNAVAILABLE"`)
}
