package connector

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"
)

// The paces of the Poller. Without webhooks, polling is the only way to follow a pull request; the
// pace spends the rate limit where the user looks.
const (
	// FocusedInterval is the pace while checks run and the session is shown.
	FocusedInterval = 15 * time.Second
	// IdleInterval is the pace otherwise, until the pull request is merged or closed.
	IdleInterval = 60 * time.Second
	// NoPullRequestInterval is the pace of a branch without a pull request. An agent opening one is
	// seen at once through Poke; this pace only catches one opened elsewhere.
	NoPullRequestInterval = 5 * time.Minute
)

// Target is a branch whose pull request and checks are watched, with the credential to read them.
// It is comparable: the same target watched twice is watched once.
type Target struct {
	Repo       RepoRef
	Branch     string
	Credential Credential
}

// Update is the pull request of a target and the checks of its head commit.
type Update struct {
	Target      Target
	PullRequest *PullRequest
	Checks      CheckSummary
	// Problem is why the last refresh failed, nil once one succeeds: ErrUnauthorized or
	// ErrForbidden (the watch stops until the credential changes, the app may offer to log in
	// again), ErrRateLimited or ErrUnavailable (the watch retries). PullRequest and Checks keep what
	// the last successful refresh read.
	Problem error
}

// Equal reports whether u and o hold the same pull request, checks and problem.
func (u Update) Equal(o Update) bool {
	if u.Target != o.Target || !errors.Is(u.Problem, o.Problem) || (u.PullRequest == nil) != (o.PullRequest == nil) {
		return false
	}
	if u.PullRequest != nil && *u.PullRequest != *o.PullRequest {
		return false
	}
	return u.Checks.Provider == o.Checks.Provider && u.Checks.Total == o.Checks.Total &&
		u.Checks.Overall == o.Checks.Overall && slices.Equal(u.Checks.Checks, o.Checks.Checks)
}

// Poller refreshes the pull request and the checks of the watched targets at an adaptive pace:
// FocusedInterval while checks run and the target is focused, IdleInterval otherwise,
// NoPullRequestInterval while the branch has no pull request, and not at all once it is merged or
// closed. It publishes an Update only when something
// changed.
type Poller interface {
	// Watch starts refreshing target, now. ErrNoConnector when no connector serves its repository,
	// ErrUnsupported when the connector holds no pull requests.
	Watch(target Target) error
	// Unwatch stops refreshing target.
	Unwatch(target Target)
	// SetFocus tells whether the session of target is shown, which quickens the pace while checks
	// run.
	SetFocus(target Target, focused bool)
	// Poke refreshes target now, even once stopped: after an agent pushed or opened a pull request.
	Poke(target Target)
	// Subscribe calls fn with every Update until unsubscribe is called. fn runs on the goroutine of
	// the target and must not block.
	Subscribe(fn func(Update)) (unsubscribe func())
	// Close stops every refresh and waits for them to end.
	Close()
}

type watch struct {
	target  Target
	pulls   PullRequests
	checks  Checks
	cancel  context.CancelFunc
	focused atomic.Bool
	poked   atomic.Bool
	// wake carries a poke or a change of focus to the goroutine of the target.
	wake chan struct{}
}

func (w *watch) signal() {
	select {
	case w.wake <- struct{}{}:
	default:
	}
}

type poller struct {
	registry Registry
	clock    Clock
	log      zerolog.Logger
	ctx      context.Context //nolint:containedctx // the life of the poller, ended by Close
	stop     context.CancelFunc
	wg       sync.WaitGroup

	mu          sync.Mutex
	watches     map[Target]*watch
	subscribers map[int]func(Update)
	nextID      int
	closed      bool
}

// NewPoller returns the poller of the connectors of registry, on the system clock.
func NewPoller(registry Registry, log zerolog.Logger) Poller {
	return NewPollerWithClock(registry, log, SystemClock())
}

// NewPollerWithClock is NewPoller on clock.
func NewPollerWithClock(registry Registry, log zerolog.Logger, clock Clock) Poller {
	ctx, stop := context.WithCancel(context.Background())
	return &poller{
		registry:    registry,
		clock:       clock,
		log:         log.With().Str("component", "connector.poller").Logger(),
		ctx:         ctx,
		stop:        stop,
		watches:     map[Target]*watch{},
		subscribers: map[int]func(Update){},
	}
}

// stopPoller closes the poller when the process stops.
func stopPoller(lc fx.Lifecycle, p Poller) {
	lc.Append(fx.StopHook(p.Close))
}

func (p *poller) Watch(target Target) error {
	c, err := p.registry.For(target.Repo)
	if err != nil {
		return err
	}
	pulls, ok := As[PullRequests](c)
	if !ok {
		return fmt.Errorf("%w: %s holds no pull requests", ErrUnsupported, c.ID())
	}
	checks, _ := As[Checks](c)

	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return ErrClosed
	}
	if _, watched := p.watches[target]; watched {
		return nil
	}
	ctx, cancel := context.WithCancel(p.ctx)
	w := &watch{target: target, pulls: pulls, checks: checks, cancel: cancel, wake: make(chan struct{}, 1)}
	p.watches[target] = w
	p.wg.Add(1)
	go p.run(ctx, w)
	return nil
}

func (p *poller) Unwatch(target Target) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if w, ok := p.watches[target]; ok {
		w.cancel()
		delete(p.watches, target)
	}
}

func (p *poller) SetFocus(target Target, focused bool) {
	if w := p.watch(target); w != nil && w.focused.Swap(focused) != focused {
		w.signal()
	}
}

func (p *poller) Poke(target Target) {
	if w := p.watch(target); w != nil {
		w.poked.Store(true)
		w.signal()
	}
}

func (p *poller) Subscribe(fn func(Update)) func() {
	p.mu.Lock()
	defer p.mu.Unlock()
	id := p.nextID
	p.nextID++
	p.subscribers[id] = fn
	return func() {
		p.mu.Lock()
		defer p.mu.Unlock()
		delete(p.subscribers, id)
	}
}

func (p *poller) Close() {
	p.mu.Lock()
	p.closed = true
	p.watches = map[Target]*watch{}
	p.mu.Unlock()
	p.stop()
	p.wg.Wait()
}

func (p *poller) watch(target Target) *watch {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.watches[target]
}

// run refreshes the target of w until its context ends: at once, then at the time next decides,
// or on a poke. A change of focus only moves the next refresh.
func (p *poller) run(ctx context.Context, w *watch) {
	defer p.wg.Done()
	last := Update{Target: w.target}
	var lastErr error
	var at time.Time
	refresh := func() {
		var update Update
		update, lastErr = p.fetch(ctx, w)
		at = p.clock.Now()
		if ctx.Err() != nil {
			// Unwatched or closed while the refresh ran: nobody waits for its answer any more.
			return
		}
		if lastErr != nil {
			p.log.Warn().Err(lastErr).Stringer("repo", w.target.Repo).Str("branch", w.target.Branch).Msg("refresh")
			update = last
			update.Problem = problemOf(lastErr)
		}
		if !update.Equal(last) {
			last = update
			p.publish(update)
		}
	}
	refresh()
	for {
		var timer <-chan time.Time
		if due := next(last, lastErr, at, w.focused.Load()); !due.IsZero() {
			wait := due.Sub(p.clock.Now())
			if wait <= 0 {
				refresh()
				continue
			}
			timer = p.clock.After(wait)
		}
		select {
		case <-ctx.Done():
			return
		case <-timer:
			refresh()
		case <-w.wake:
			if w.poked.Swap(false) {
				refresh()
			}
		}
	}
}

// next is when to refresh again after a refresh at at; zero when only a poke should.
func next(last Update, err error, at time.Time, focused bool) time.Time {
	var limited *RateLimitError
	switch {
	case errors.As(err, &limited):
		return later(limited.Reset, at.Add(IdleInterval))
	case errors.Is(err, ErrUnauthorized), errors.Is(err, ErrForbidden):
		// The credential is part of the target: it cannot get better until it is replaced.
		return time.Time{}
	case err != nil:
		return at.Add(IdleInterval)
	case last.PullRequest == nil:
		return at.Add(NoPullRequestInterval)
	case last.PullRequest.State != PullRequestOpen:
		return time.Time{}
	case focused && last.Checks.Running():
		return at.Add(FocusedInterval)
	default:
		return at.Add(IdleInterval)
	}
}

// problemOf reduces err to the sentinel an Update carries.
func problemOf(err error) error {
	for _, known := range []error{ErrUnauthorized, ErrForbidden, ErrRateLimited} {
		if errors.Is(err, known) {
			return known
		}
	}
	return ErrUnavailable
}

func later(a, b time.Time) time.Time {
	if a.After(b) {
		return a
	}
	return b
}

func (p *poller) fetch(ctx context.Context, w *watch) (Update, error) {
	t := w.target
	pr, err := w.pulls.ForBranch(ctx, t.Credential, t.Repo, t.Branch)
	if err != nil {
		return Update{}, fmt.Errorf("read the pull request: %w", err)
	}
	update := Update{Target: t, PullRequest: pr}
	if pr == nil || w.checks == nil || pr.HeadSHA == "" {
		return update, nil
	}
	update.Checks, err = w.checks.ForCommit(ctx, t.Credential, t.Repo, pr.HeadSHA)
	if err != nil {
		return Update{}, fmt.Errorf("read the checks: %w", err)
	}
	return update, nil
}

func (p *poller) publish(update Update) {
	p.mu.Lock()
	subscribers := make([]func(Update), 0, len(p.subscribers))
	for _, fn := range p.subscribers {
		subscribers = append(subscribers, fn)
	}
	p.mu.Unlock()
	for _, fn := range subscribers {
		fn(update)
	}
}
