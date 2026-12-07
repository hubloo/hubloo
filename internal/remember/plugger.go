package remember

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"sync"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/keystore"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// DefaultWait bounds how long the start of a session waits for remember to tell whether its user
// joined it and what to plug, the first time it is asked: past it, the session starts without
// Remember, and what remember tells serves the next one.
const DefaultWait = 2 * time.Second

// DefaultRefreshAfter is how long what remember told of a user who joined it serves before it is
// asked again, behind the start of a session, which does not wait for it.
const DefaultRefreshAfter = time.Minute

// DefaultWatchEvery is how often the Plugger, once warmed, looks whether the executable of remember
// changed.
const DefaultWatchEvery = time.Minute

// InternalVariable tells, set to "1" in the environment of an agent, the hooks and the MCP server of
// Remember to do nothing.
const InternalVariable = "REMEMBER_INTERNAL"

// unavailableHome is the home of an agent whose user has no home the service could find: remember
// refuses a home that is not an absolute path, so the hooks of Remember the user settings may hold
// stop there rather than write into the home of the default user.
const unavailableHome = "unavailable"

// Plugger plugs Remember into the sessions of Claude Code of the users who joined it on the machine,
// and gives their Remember the credentials of those sessions.
type Plugger interface {
	// ClaudeCode returns what plugs Remember into a session of Claude Code that starts, and gives
	// the credentials of the session to the remember of its user behind its answer. The agent of a
	// user other than the default one always gets the home of that user, so that the hooks of
	// Remember the user settings of Claude Code may hold never write into the home of another; an
	// agent whose user has no home it can find gets Remember turned off.
	// Nothing more is plugged, and the session runs as without Remember, into an agent aside, when
	// remember is not found, the user has not joined it, remember does not tell in time, or the
	// claude of the session is older than its hooks need.
	ClaudeCode(ctx context.Context, session Session) Plugged
	// Warm asks remember, behind the start of the service, what it tells of the default user of
	// users once the environment of the agents is resolved, as a start of theirs asks it, then
	// looks at the executable of remember every while: a remember updated is asked again for each
	// user it told joined it who is still one of users, before their next start, from their home
	// alone. A start then rarely waits for remember.
	Warm(users user.UserRepository)
	// Close cuts short and waits for what runs behind the starts: the looks, the gifts and the
	// watch of Warm.
	Close()
}

// Session is a session of Claude Code whose agent starts.
type Session struct {
	// UserID is the user of the session.
	UserID string
	// Env are the variables of the settings of the session: its credentials, and the folder of its
	// settings of Claude Code when it moves it.
	Env map[string]string
	// ClaudeVersion is the version of the claude the agent runs; empty when unknown.
	ClaudeVersion string
	// Aside tells an agent started beside the session to answer a question about it, given no
	// message, which Remember would take for the session starting and ending.
	Aside bool
}

// Plugged is what plugs Remember into one session of Claude Code; its zero value plugs nothing.
type Plugged struct {
	// Env are the variables the session gets over its own: the home of the user, HomeVariable, but
	// for the default user, and those of the plug.
	Env map[string]string
	// Hooks is the hooks object the settings of the session get beside the hooks of the user; nil
	// when the user settings of Claude Code hold them already.
	Hooks json.RawMessage
	// MCPServers is the mcpServers map the session gets beside its own servers; nil when the user
	// settings of Claude Code hold them already.
	MCPServers json.RawMessage
}

// PluggerOptions tune the Plugger; a zero field takes its default.
type PluggerOptions struct {
	// Wait bounds how long a start waits for remember; DefaultWait by default.
	Wait time.Duration
	// RefreshAfter is how long what remember told of a user who joined serves; DefaultRefreshAfter
	// by default.
	RefreshAfter time.Duration
	// GiveTimeout bounds a run of remember credentials; DefaultGiveTimeout by default.
	GiveTimeout time.Duration
	// WatchEvery is how often the executable of remember is looked at once warmed;
	// DefaultWatchEvery by default.
	WatchEvery time.Duration
	// Now is the clock; time.Now by default.
	Now func() time.Time
}

type plugger struct {
	cli     CLI
	sys     system.System
	keys    keystore.KeyStore
	log     zerolog.Logger
	options PluggerOptions

	// ctx is the lifetime of what runs behind the starts, which Close ends.
	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup

	// mu guards looks, looking and withoutLocal.
	mu sync.Mutex
	// looks are what remember told of the homes of the users who joined it.
	looks map[lookKey]*look
	// looking holds the look under way at a home, closed once it ended.
	looking map[lookKey]chan struct{}
	// withoutLocal are the remembers that know no status --local: their full status tells instead.
	withoutLocal map[program]bool

	gifts gifts
}

// look is what remember told of the home of a user who joined it.
type look struct {
	// userID is the user of the home.
	userID string
	// exe is the remember that told it: another one is asked again.
	exe program
	at  time.Time
	// account is the account of the user on their server.
	account account
	// plug is what to plug into a session of the user; nil while remember plug fails.
	plug *Plug
}

// program is one remember of the machine: its path, and the stamp an update changes.
type program struct {
	path  string
	stamp system.Stamp
}

// account is the server a user joined and the name it knows them by: the credentials given to one
// account are given again to another.
type account struct {
	server, person string
}

// lookKey is where what remember tells of a home is kept: per home, and per folder of the settings
// of Claude Code, which tell whether those settings hold Remember.
type lookKey struct {
	home, claudeConfig string
}

// NewPlugger returns the Plugger of the remember cli runs, the HMACs of the credentials it gives
// under the key of keys.
func NewPlugger(cli CLI, sys system.System, keys keystore.KeyStore, log zerolog.Logger) Plugger {
	return NewPluggerWithOptions(cli, sys, keys, log, PluggerOptions{})
}

// NewPluggerWithOptions is NewPlugger tuned by opts.
func NewPluggerWithOptions(cli CLI, sys system.System, keys keystore.KeyStore, log zerolog.Logger, opts PluggerOptions) Plugger {
	if opts.Wait <= 0 {
		opts.Wait = DefaultWait
	}
	if opts.RefreshAfter <= 0 {
		opts.RefreshAfter = DefaultRefreshAfter
	}
	if opts.GiveTimeout <= 0 {
		opts.GiveTimeout = DefaultGiveTimeout
	}
	if opts.WatchEvery <= 0 {
		opts.WatchEvery = DefaultWatchEvery
	}
	if opts.Now == nil {
		opts.Now = time.Now
	}
	ctx, cancel := context.WithCancel(context.Background())
	return &plugger{
		cli: cli, sys: sys, keys: keys, log: log.With().Str("component", "remember").Logger(), options: opts,
		ctx: ctx, cancel: cancel, looks: map[lookKey]*look{}, looking: map[lookKey]chan struct{}{},
		withoutLocal: map[program]bool{},
		gifts:        gifts{given: map[string]gift{}, users: map[string]*sync.Mutex{}},
	}
}

func (p *plugger) ClaudeCode(ctx context.Context, session Session) Plugged {
	home, err := p.cli.Home(ctx, session.UserID)
	if err != nil {
		// Without the home of the user, which a default user unknown leaves unknown too, the hooks
		// of Remember the user settings may hold would write into the home of the default user.
		p.log.Warn().Str("user_id", session.UserID).Str("code", "REMEMBER_NO_HOME").
			Msg("the session starts with remember turned off: the home of its user is unknown")
		return Plugged{Env: map[string]string{HomeVariable: unavailableHome, InternalVariable: "1"}}
	}
	isolated := Plugged{Env: home.Env()}
	if len(isolated.Env) == 0 {
		isolated.Env = nil
	}
	if session.Aside || p.ctx.Err() != nil {
		return isolated
	}
	exe, found := p.executable(ctx)
	if !found {
		return isolated
	}
	key := lookKey{home: home.Dir, claudeConfig: session.Env[ClaudeConfigVariable]}
	last, looking := p.known(session.UserID, key, exe)
	if last == nil {
		last = p.await(ctx, session.UserID, key, looking)
	}
	if last == nil || last.exe != exe {
		return isolated
	}
	p.give(session.UserID, last.account, exe, CredentialsOf(session.Env))
	if last.plug == nil || !p.runsIn(session, last.plug) {
		return isolated
	}
	return plugged(home, last.plug)
}

// executable returns the remember of the machine in the environment of the agents known now, which
// the start of a session never waits for the login shell to resolve; false when there is none.
func (p *plugger) executable(ctx context.Context) (program, bool) {
	path, found := p.cli.FindNow(ctx)
	if !found {
		return program{}, false
	}
	stamp, err := p.sys.Stat(path)
	if err != nil {
		return program{}, false
	}
	return program{path: path, stamp: stamp}, true
}

// known returns what exe told of the home of key, and asks it again behind when it is old: nil, and
// the look under way, when it told nothing yet.
func (p *plugger) known(userID string, key lookKey, exe program) (*look, chan struct{}) {
	p.mu.Lock()
	defer p.mu.Unlock()
	last := p.looks[key]
	if last != nil && last.exe != exe {
		delete(p.looks, key)
		last = nil
	}
	var looking chan struct{}
	if last == nil || p.options.Now().Sub(last.at) >= p.options.RefreshAfter {
		looking = p.lookLocked(userID, key, exe, true)
	}
	return last, looking
}

// runsIn tells whether the hooks of plug run in the claude of session, logging by its code why not:
// a claude of an unknown version is let try.
func (p *plugger) runsIn(session Session, plug *Plug) bool {
	if plug.MinClaudeCode == "" || session.ClaudeVersion == "" {
		return true
	}
	older, err := compat.CompareVersions(session.ClaudeVersion, plug.MinClaudeCode)
	switch {
	case err != nil:
		p.log.Warn().Str("user_id", session.UserID).Str("code", compat.ErrVersionUnreadable.Error()).
			Msg("the session starts without remember")
		return false
	case older < 0:
		p.log.Warn().Str("user_id", session.UserID).Str("code", compat.ErrClaudeTooOld.Error()).
			Str("claude_version", session.ClaudeVersion).Str("needed", plug.MinClaudeCode).
			Msg("the session starts without remember: its claude is older than the hooks of remember need")
		return false
	}
	return true
}

// plugged is what plugs plug into a session of the user of home: the home over the variables of
// the plug, since the service decides it, and the hooks and the servers unless the user settings of
// Claude Code hold them.
func plugged(home Home, plug *Plug) Plugged {
	env := maps.Clone(plug.Env)
	if env == nil {
		env = map[string]string{}
	}
	delete(env, HomeVariable)
	maps.Copy(env, home.Env())
	out := Plugged{Env: env}
	if !plug.Present {
		out.Hooks, out.MCPServers = plug.Hooks, plug.MCPServers
	}
	return out
}

// await waits for the look under way at key, within the wait of the options, and returns what
// remember told when it says the user joined it.
func (p *plugger) await(ctx context.Context, userID string, key lookKey, looking chan struct{}) *look {
	timer := time.NewTimer(p.options.Wait)
	defer timer.Stop()
	select {
	case <-looking:
	case <-timer.C:
		p.log.Info().Str("user_id", userID).Msg("remember did not tell in time: the session starts without it")
	case <-ctx.Done():
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.looks[key]
}

// lookLocked asks remember behind the start, unless it is already asked, and returns the channel
// closed once it answered; the caller holds mu. server lets it ask the server of a remember older
// than its local status.
func (p *plugger) lookLocked(userID string, key lookKey, exe program, server bool) chan struct{} {
	if looking, ok := p.looking[key]; ok {
		return looking
	}
	looking := make(chan struct{})
	p.looking[key] = looking
	started := p.backgroundLocked(func(ctx context.Context) {
		looked, keep := p.look(ctx, userID, key, exe, server)
		p.mu.Lock()
		defer p.mu.Unlock()
		switch {
		case looked != nil:
			if before := p.looks[key]; looked.plug == nil && before != nil && before.exe == exe {
				// A plug that failed leaves what the same remember plugged before.
				looked.plug = before.plug
			}
			p.looks[key] = looked
		case !keep:
			delete(p.looks, key)
		case p.looks[key] != nil:
			// A look that failed leaves what remember told before, asked again a while later.
			p.looks[key].at = p.options.Now()
		}
		delete(p.looking, key)
		close(looking)
	})
	if !started {
		delete(p.looking, key)
		close(looking)
	}
	return looking
}

// look asks remember whether the user joined it, then what to plug into their sessions whose
// settings of Claude Code are in the folder of key. It returns nil when they have not, or when
// remember could not tell, keep then saying to keep what it told before.
func (p *plugger) look(ctx context.Context, userID string, key lookKey, exe program, server bool) (*look, bool) {
	log := p.log.With().Str("user_id", userID).Logger()
	at := p.options.Now()
	status, err := p.statusOf(ctx, userID, exe, server)
	switch {
	case errors.Is(err, ErrNoLocalStatus):
		// A remember older than its local status is asked by the next start of the user; what the
		// remember before told, which no start takes, is forgotten.
		return nil, false
	case err != nil:
		log.Warn().Str("code", codeOf(err)).Msg("ask remember whether the user joined it")
		return nil, true
	}
	if !status.Joined() {
		return nil, false
	}
	looked := &look{userID: userID, exe: exe, at: at, account: account{server: status.Server, person: status.Person}}
	plug, err := p.cli.Plug(ctx, exe.path, userID, key.claudeConfig)
	if err != nil {
		// The user joined: their sessions run with what remember plugged before, or without
		// Remember until it plugs, and their credentials still go to their server.
		log.Warn().Str("code", codeOf(err)).Msg("ask remember what to plug into the sessions of Claude Code")
		return looked, false
	}
	looked.plug = &plug
	return looked, false
}

// statusOf tells whether userID joined remember from their home alone: that needs nothing of their
// server, which a start does not wait for, and the hooks of Remember bear with a server that does
// not answer. A remember older than its local status tells with its full status, which waits for
// the server: exe is kept as such until another remember takes its place. Without server, it is
// asked nothing more: ErrNoLocalStatus.
func (p *plugger) statusOf(ctx context.Context, userID string, exe program, server bool) (Status, error) {
	p.mu.Lock()
	withoutLocal := p.withoutLocal[exe]
	p.mu.Unlock()
	if !withoutLocal {
		status, err := p.cli.LocalStatusOf(ctx, exe.path, userID)
		if !errors.Is(err, ErrNoLocalStatus) {
			return status, err
		}
		p.mu.Lock()
		p.withoutLocal[exe] = true
		p.mu.Unlock()
		p.log.Info().Str("code", ErrNoLocalStatus.Error()).
			Msg("remember is older than its local status: a start waits for its server until it is updated")
	}
	if !server {
		return Status{}, ErrNoLocalStatus
	}
	return p.cli.StatusOf(ctx, exe.path, userID)
}

func (p *plugger) Warm(users user.UserRepository) {
	p.background(func(ctx context.Context) {
		// The first look waits for the environment of the agents, which the login shell resolves as
		// the service starts: a start takes the one known then.
		_, _ = p.cli.Find(ctx)
		if def, err := users.EnsureDefault(ctx); err != nil {
			if ctx.Err() == nil {
				p.log.Warn().Err(err).Msg("ask remember what it tells of the default user")
			}
		} else if home, err := p.cli.Home(ctx, def.ID); err == nil {
			if exe, found := p.executable(ctx); found {
				p.known(def.ID, lookKey{home: home.Dir}, exe)
			}
		}
		ticker := time.NewTicker(p.options.WatchEvery)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				p.watch(ctx, users)
			}
		}
	})
}

// watch asks remember again behind, once its executable changed, what it tells of each user it
// told joined it who is still one of users: their next start finds what the remember updated told.
// A user removed is forgotten, never run remember for: their home stays as they left it.
func (p *plugger) watch(ctx context.Context, users user.UserRepository) {
	exe, found := p.executable(ctx)
	if !found {
		return
	}
	p.mu.Lock()
	told := map[lookKey]string{}
	for key, last := range p.looks {
		if last.exe != exe {
			told[key] = last.userID
		}
	}
	p.mu.Unlock()
	exists := map[string]bool{}
	for key, userID := range told {
		if _, asked := exists[userID]; !asked {
			_, err := users.Get(ctx, userID)
			if err != nil && !errors.Is(err, user.ErrNotFound) {
				// Asked again at the next look at the executable.
				continue
			}
			exists[userID] = err == nil
		}
		p.mu.Lock()
		switch last := p.looks[key]; {
		case last == nil || last.exe == exe:
			// A start asked the remember updated meanwhile.
		case !exists[userID]:
			delete(p.looks, key)
		default:
			p.lookLocked(userID, key, exe, false)
		}
		p.mu.Unlock()
	}
}

// background runs f behind the start of a session, with the lifetime of the Plugger; nothing once
// it is closed.
func (p *plugger) background(f func(ctx context.Context)) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.backgroundLocked(f)
}

// backgroundLocked is background for a caller that holds mu, which Close takes to end the lifetime:
// no f starts once Close waits. It tells whether f started.
func (p *plugger) backgroundLocked(f func(ctx context.Context)) bool {
	if p.ctx.Err() != nil {
		return false
	}
	p.wg.Go(func() { f(p.ctx) })
	return true
}

func (p *plugger) Close() {
	p.mu.Lock()
	p.cancel()
	p.mu.Unlock()
	p.wg.Wait()
}
