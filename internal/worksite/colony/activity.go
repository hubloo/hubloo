package colony

import (
	"context"
	"errors"
	"maps"
	"slices"
	"sync"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/worksite"
)

// The waits of the activity before it subscribes again to the events of a colony that ended them.
const (
	// DefaultEventsRetry is the first wait, and the wait after a subscription that started.
	DefaultEventsRetry = time.Second
	// DefaultEventsMaxRetry bounds the wait after subscriptions that failed in a row: as long as a
	// colony found unusable is not looked at again.
	DefaultEventsMaxRetry = DefaultRetryAfter
)

// codeEventsFailed is the code logged for a subscription that ended on an error of no known code.
const codeEventsFailed = "COLONY_EVENTS_FAILED"

// Watch starts following what the queue of the machine runs and holds for the environment name.
// The first site watched subscribes to the events of the service of Colony, once it is found
// usable, which may start it.
func (p *provider) Watch(name string) { p.activity.watch(name) }

// Unwatch undoes one Watch of the environment name; once no environment is watched, the events
// are no longer followed, and what they told is forgotten.
func (p *provider) Unwatch(name string) { p.activity.unwatch(name) }

// Of returns the runs of the environment name: nothing for an environment not watched. The service
// of Colony tells the queue only as it changes, so the runs under way as the activity subscribes
// are known from the next change on, and when a run started only when its start was seen.
func (p *provider) Of(name string) worksite.SiteActivity { return p.activity.of(name) }

// Subscribe calls fn with the name of each watched environment whose runs changed, on the
// goroutine that follows the events, one call at a time.
func (p *provider) Subscribe(fn func(name string)) func() { return p.activity.subscribe(fn) }

// Close stops following the events, and waits for the goroutine that follows them.
func (p *provider) Close() { p.activity.close() }

// activity follows the events of the service of Colony while an environment is watched, and keeps
// the queue of the machine they tell.
type activity struct {
	detector *detector
	log      zerolog.Logger
	retry    time.Duration
	maxRetry time.Duration

	// following counts the goroutines that follow the events; notifying serializes the calls of
	// the subscribers.
	following sync.WaitGroup
	notifying sync.Mutex

	// mu guards what follows.
	mu sync.Mutex
	// watched counts the Watch of each environment not undone yet.
	watched     map[string]int
	subscribers map[int]func(string)
	nextID      int
	// stop ends the following under way; nil while nothing is followed.
	stop   context.CancelFunc
	closed bool
	// started is when the service whose events are followed started; zero before its first hello.
	started time.Time
	// running and waiting are the queue of the machine, as the events last told it.
	running, waiting []Run
	// since holds when each run was seen starting, by its identifier.
	since map[string]time.Time
}

func newActivity(d *detector, log zerolog.Logger, opts Options) *activity {
	if opts.EventsRetry <= 0 {
		opts.EventsRetry = DefaultEventsRetry
	}
	if opts.EventsMaxRetry < opts.EventsRetry {
		opts.EventsMaxRetry = max(DefaultEventsMaxRetry, opts.EventsRetry)
	}
	return &activity{
		detector: d, log: log, retry: opts.EventsRetry, maxRetry: opts.EventsMaxRetry,
		watched: map[string]int{}, subscribers: map[int]func(string){}, since: map[string]time.Time{},
	}
}

func (a *activity) watch(name string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.closed {
		return
	}
	a.watched[name]++
	if a.stop != nil {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	a.stop = cancel
	a.following.Add(1)
	go a.follow(ctx)
}

func (a *activity) unwatch(name string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	switch a.watched[name] {
	case 0:
		return
	case 1:
		delete(a.watched, name)
	default:
		a.watched[name]--
	}
	if len(a.watched) > 0 || a.stop == nil {
		return
	}
	// The events missed until the next subscription would leave the queue wrong.
	a.stop()
	a.stop = nil
	a.forget()
	a.started = time.Time{}
}

func (a *activity) of(name string) worksite.SiteActivity {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.watched[name] == 0 {
		return worksite.SiteActivity{}
	}
	return a.site(name)
}

func (a *activity) subscribe(fn func(name string)) func() {
	a.mu.Lock()
	defer a.mu.Unlock()
	id := a.nextID
	a.nextID++
	a.subscribers[id] = fn
	return func() {
		a.mu.Lock()
		defer a.mu.Unlock()
		delete(a.subscribers, id)
	}
}

func (a *activity) close() {
	a.mu.Lock()
	a.closed = true
	if a.stop != nil {
		a.stop()
		a.stop = nil
	}
	a.mu.Unlock()
	a.following.Wait()
}

// follow subscribes to the events of the service of Colony until ctx ends, again after each
// subscription that ends: after the first wait when it had started, after a wait that doubles up to
// maxRetry while they fail.
func (a *activity) follow(ctx context.Context) {
	defer a.following.Done()
	wait := a.retry
	for {
		next := min(wait*2, a.maxRetry)
		if a.subscription(ctx) {
			wait, next = a.retry, a.retry
		}
		timer := time.NewTimer(wait)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
		}
		wait = next
	}
}

// subscription subscribes to the events once Colony is found usable, and applies them until the
// stream ends; it returns whether the subscription started. It logs only codes and counts: the
// errors of the client name the folders of the user.
func (a *activity) subscription(ctx context.Context) bool {
	d := a.detector.detect(ctx)
	if !d.status.Usable() {
		a.log.Debug().Str("problem", d.status.Problem).Msg("colony is not usable: its events are not followed")
		return false
	}
	stream, err := d.service.Events(ctx)
	if err != nil {
		_ = a.detector.failed(err)
		if ctx.Err() == nil {
			a.log.Warn().Str("code", codeOf(err)).Msg("subscribe to the events of colony")
		}
		return false
	}
	defer func() { _ = stream.Close() }()
	started := stream.Started()
	a.change(ctx, func() {
		if !a.started.IsZero() && !started.Equal(a.started) {
			// The service started again: the runs of the one before went with it.
			a.forget()
		}
		a.started = started
	})
	a.log.Info().Int("environments", a.count()).Msg("follow the events of colony")
	for {
		event, err := stream.Next()
		if err != nil {
			if errors.Is(err, ErrUnreachable) {
				// The service went away, and its queue with it.
				a.change(ctx, a.forget)
			}
			_ = a.detector.failed(err)
			if ctx.Err() == nil {
				a.log.Info().Str("code", codeOf(err)).Msg("the events of colony ended: subscribe again")
			}
			return true
		}
		a.change(ctx, func() { a.apply(event) })
	}
}

// apply records an event; the caller holds mu.
func (a *activity) apply(event Event) {
	switch event.Kind {
	case EventRunStarted:
		a.since[event.Run.ID] = event.Time
	case EventRunEnded:
		delete(a.since, event.Run.ID)
		ended := func(r Run) bool { return r.ID == event.Run.ID }
		a.running = slices.DeleteFunc(a.running, ended)
		a.waiting = slices.DeleteFunc(a.waiting, ended)
	case EventQueue:
		a.running, a.waiting = slices.Clone(event.Running), slices.Clone(event.Waiting)
		// A run seen starting before the queue told it runs keeps its time; one the queue no longer
		// holds has none to keep.
		for id := range a.since {
			if !slices.ContainsFunc(a.running, func(r Run) bool { return r.ID == id }) &&
				!slices.ContainsFunc(a.waiting, func(r Run) bool { return r.ID == id }) {
				delete(a.since, id)
			}
		}
	}
}

// forget drops the queue; the caller holds mu.
func (a *activity) forget() {
	a.running, a.waiting = nil, nil
	a.since = map[string]time.Time{}
}

// change applies fn under mu unless ctx ended, as when nothing is watched any more, then tells the
// subscribers each watched environment whose runs changed.
func (a *activity) change(ctx context.Context, fn func()) {
	a.notifying.Lock()
	defer a.notifying.Unlock()
	a.mu.Lock()
	if ctx.Err() != nil {
		a.mu.Unlock()
		return
	}
	before := a.sites()
	fn()
	after := a.sites()
	subscribers := slices.Collect(maps.Values(a.subscribers))
	a.mu.Unlock()
	for _, name := range slices.Sorted(maps.Keys(after)) {
		if sameActivity(before[name], after[name]) {
			continue
		}
		for _, fn := range subscribers {
			fn(name)
		}
	}
}

// sites returns the runs of every watched environment; the caller holds mu.
func (a *activity) sites() map[string]worksite.SiteActivity {
	out := make(map[string]worksite.SiteActivity, len(a.watched))
	for name := range a.watched {
		out[name] = a.site(name)
	}
	return out
}

// site returns the runs of the environment name; the caller holds mu.
func (a *activity) site(name string) worksite.SiteActivity {
	var runs []worksite.Run
	for _, r := range a.running {
		if r.Environment == name {
			runs = append(runs, worksite.Run{ID: r.ID, Command: r.Command, Since: a.since[r.ID]})
		}
	}
	for i, r := range a.waiting {
		if r.Environment == name {
			runs = append(runs, worksite.Run{ID: r.ID, Command: r.Command, Waiting: true, Place: i + 1})
		}
	}
	return worksite.SiteActivity{Runs: runs}
}

// count returns how many environments are watched.
func (a *activity) count() int {
	a.mu.Lock()
	defer a.mu.Unlock()
	return len(a.watched)
}

func sameActivity(x, y worksite.SiteActivity) bool {
	return slices.EqualFunc(x.Runs, y.Runs, func(r, s worksite.Run) bool {
		return r.ID == s.ID && r.Command == s.Command && r.Waiting == s.Waiting && r.Place == s.Place &&
			r.Since.Equal(s.Since)
	})
}

// codeOf returns the stable code of why a subscription ended, never its text, which may name
// folders of the user.
func codeOf(err error) string {
	for _, known := range []error{ErrDropped, ErrUnreachable, ErrIncompatibleAPI, context.Canceled, context.DeadlineExceeded} {
		if errors.Is(err, known) {
			return known.Error()
		}
	}
	return codeEventsFailed
}
