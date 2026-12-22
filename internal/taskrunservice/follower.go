package taskrunservice

import (
	"context"
	"fmt"
	"sync"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// retryAfter is how long what failed waits before it is tried again.
const retryAfter = 10 * time.Second

// follower catches up with the executions of each user it watches whenever something may have changed
// for them: a task, or the session of a task. What changed is never read from the events, only that
// something did, so that one missed is made up for by the next.
type follower struct {
	bus     bus.Bus
	catchUp func(ctx context.Context, userID string)
	// wrote is told of each message of the user in a session.
	wrote func(ctx context.Context, userID, sessionID string) error
	log   zerolog.Logger
	// ctx ends with the service.
	ctx    context.Context //nolint:containedctx // the life of the follower, ended by stop
	cancel context.CancelFunc
	// works counts the goroutines, which stop waits for.
	works sync.WaitGroup

	mu      sync.Mutex
	stopped bool
	// wakes holds the wake of each user watched.
	wakes map[string]chan struct{}
	// under holds what is under way (do), by key.
	under map[string]bool
	// looks holds the kicks to come (later), by user and delay: one is enough, since what it finds asks
	// for the next.
	looks map[look]bool
}

// look is a kick of a user after a delay.
type look struct {
	userID string
	after  time.Duration
}

func newFollower(b bus.Bus, log zerolog.Logger) *follower {
	ctx, cancel := context.WithCancel(context.Background())
	return &follower{
		bus: b, log: log, ctx: ctx, cancel: cancel, wakes: map[string]chan struct{}{}, under: map[string]bool{}, looks: map[look]bool{},
	}
}

// watch follows the executions of a user from now on, once.
func (f *follower) watch(userID string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.stopped || f.wakes[userID] != nil {
		return
	}
	wake := make(chan struct{}, 1)
	f.wakes[userID] = wake
	sub := f.bus.Subscribe(userID)
	f.works.Go(func() { f.loop(userID, wake, sub) })
}

// loop catches up with the executions of a user each time it is woken, until the follower stops.
func (f *follower) loop(userID string, wake chan struct{}, sub bus.Subscription) {
	defer func() { sub.Close() }()
	for {
		select {
		case <-f.ctx.Done():
			return
		case <-wake:
			f.catchUp(f.ctx, userID)
		case frame, ok := <-sub.Frames():
			if !ok {
				// It fell behind: what it missed shows in what is kept.
				sub = f.bus.Subscribe(userID)
			}
			if !ok || concerns(frame) {
				f.kick(userID)
			}
			if it := frame.GetEvent().GetItem(); it.GetUserMessage() != nil && it.GetUserMessage().GetSender() == nil {
				f.do(userID, "wrote "+it.GetId(), func(ctx context.Context) error { return f.wrote(ctx, userID, it.GetSessionId()) })
			}
		}
	}
}

// concerns tells whether a frame may change something for an execution.
func concerns(frame *hubloov1.ServerFrame) bool {
	event := frame.GetEvent()
	if event.GetTaskChanged() != nil {
		return true
	}
	sess := event.GetSession()
	return sess.GetTaskId() != "" || sess.GetDeleted()
}

// kick has the follower catch up with the executions of a user soon; a user not watched has none.
func (f *follower) kick(userID string) {
	f.mu.Lock()
	wake := f.wakes[userID]
	f.mu.Unlock()
	if wake == nil {
		return
	}
	select {
	case wake <- struct{}{}:
	default:
	}
}

// later kicks a user after d, or sooner when such a kick is to come already.
func (f *follower) later(userID string, d time.Duration) {
	f.mu.Lock()
	defer f.mu.Unlock()
	next := look{userID: userID, after: d}
	if f.stopped || f.looks[next] {
		return
	}
	f.looks[next] = true
	f.works.Go(func() {
		timer := time.NewTimer(d)
		defer timer.Stop()
		select {
		case <-timer.C:
			f.mu.Lock()
			delete(f.looks, next)
			f.mu.Unlock()
			f.kick(userID)
		case <-f.ctx.Done():
		}
	})
}

// do runs fn on a goroutine of its own, unless what key names is under way already, then catches up
// again: at once, or later when fn failed.
func (f *follower) do(userID, key string, fn func(ctx context.Context) error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.stopped || f.under[key] {
		return
	}
	f.under[key] = true
	f.works.Go(func() {
		err := fn(f.ctx)
		f.mu.Lock()
		delete(f.under, key)
		f.mu.Unlock()
		if err == nil {
			f.kick(userID)
			return
		}
		if f.ctx.Err() == nil {
			f.log.Warn().Err(err).Str("work", key).Msg("go on with an execution")
			f.later(userID, retryAfter)
		}
	})
}

// stop ends what the follower does and waits for it until ctx is done.
func (f *follower) stop(ctx context.Context) error {
	f.mu.Lock()
	f.stopped = true
	f.mu.Unlock()
	f.cancel()
	ended := make(chan struct{})
	go func() {
		f.works.Wait()
		close(ended)
	}()
	select {
	case <-ended:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("wait for the executions: %w", ctx.Err())
	}
}
