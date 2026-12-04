package colony_test

import (
	"bytes"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/worksite/colony"
	"github.com/hubloo/hubloo/internal/worksite/worksitetest"
)

func TestActivityContract(t *testing.T) {
	t.Parallel()
	worksitetest.RunActivity(t, func(t *testing.T) worksitetest.ActivityHarness {
		s := newSetup(t)
		return worksitetest.ActivityHarness{
			Activity: s.colony,
			Queue: func(t *testing.T, running, waiting []worksitetest.QueuedRun) {
				t.Helper()
				s.fake.listening(t, 1)
				s.fake.publish(queue(running, waiting))
			},
		}
	})
}

// runsOfA waits until the environment env-a shows want runs.
func runsOfA(t *testing.T, s setup, want int) {
	t.Helper()
	require.Eventually(t, func() bool {
		return len(s.colony.Of("env-a").Runs) == want
	}, timeout, time.Millisecond, "%d runs of env-a", want)
}

// told records the environments a subscriber hears of.
type told struct {
	mu    sync.Mutex
	names []string
}

func (h *told) record(name string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.names = append(h.names, name)
}

func (h *told) count() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return len(h.names)
}

// runOfA is a run of the environment env-a.
func runOfA(command string) colony.Run {
	return colony.Run{ID: "env-a/" + command, Environment: "env-a", Command: command}
}

func TestNothingIsReachedWhileNothingIsWatched(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	unsubscribe := s.colony.Subscribe(func(string) {})
	defer unsubscribe()

	assert.Empty(t, s.colony.Of("env-a").Runs)
	s.colony.Unwatch("env-a")

	versions, _ := s.fake.calls()
	assert.Zero(t, versions, "nothing looks for colony, which would start its service")
}

func TestAWatchedEnvironmentKeepsWhenItsRunsStarted(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	var heard told
	defer s.colony.Subscribe(heard.record)()
	s.colony.Watch("env-a")
	s.fake.listening(t, 1)
	first, second := time.Date(2026, 12, 4, 9, 1, 0, 0, time.UTC), time.Date(2026, 12, 4, 9, 2, 0, 0, time.UTC)

	// The service may tell a run started before or after the queue that holds it.
	s.fake.publish(
		colony.Event{Kind: colony.EventRunStarted, Time: first, Run: runOfA("test")},
		colony.Event{Kind: colony.EventQueue, Running: []colony.Run{runOfA("test"), runOfA("lint")}},
		colony.Event{Kind: colony.EventRunStarted, Time: second, Run: runOfA("lint")},
	)

	require.Eventually(t, func() bool {
		runs := s.colony.Of("env-a").Runs
		return len(runs) == 2 && runs[1].Since.Equal(second)
	}, timeout, time.Millisecond)
	runs := s.colony.Of("env-a").Runs
	assert.Equal(t, worksite.Run{ID: "env-a/test", Command: "test", Since: first}, runs[0])
	assert.Equal(t, worksite.Run{ID: "env-a/lint", Command: "lint", Since: second}, runs[1])
	assert.Equal(t, 2, heard.count(), "told of the queue, then of when lint started")
}

func TestARunThatEndedLeavesItsEnvironment(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.colony.Watch("env-a")
	s.fake.listening(t, 1)
	s.fake.publish(
		colony.Event{Kind: colony.EventQueue, Running: []colony.Run{runOfA("test")}, Waiting: []colony.Run{runOfA("lint")}},
	)
	runsOfA(t, s, 2)

	s.fake.publish(
		colony.Event{Kind: colony.EventRunEnded, Run: runOfA("test")},
		colony.Event{Kind: colony.EventRunEnded, Run: runOfA("lint")},
	)

	runsOfA(t, s, 0)
}

func TestASubscriberDroppedSubscribesAgainAndKeepsTheQueue(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.colony.Watch("env-a")
	s.fake.listening(t, 1)
	s.fake.publish(queue([]worksitetest.QueuedRun{{Site: "env-a", Command: "test"}}, nil))
	runsOfA(t, s, 1)

	s.fake.end(fmt.Errorf("%w: fell behind", colony.ErrDropped))

	assert.Equal(t, 2, s.fake.listening(t, 1), "subscribed again")
	assert.Len(t, s.colony.Of("env-a").Runs, 1, "the same service still runs it")
	versions, _ := s.fake.calls()
	assert.Equal(t, 1, versions, "colony is not looked at again")
}

func TestAServiceStartedAgainLosesTheRunsOfTheOneBefore(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.colony.Watch("env-a")
	s.fake.listening(t, 1)
	s.fake.publish(queue([]worksitetest.QueuedRun{{Site: "env-a", Command: "test"}}, nil))
	runsOfA(t, s, 1)

	s.fake.set(func(f *fakeColony) { f.started = f.started.Add(time.Hour) })
	s.fake.end(fmt.Errorf("%w: fell behind", colony.ErrDropped))

	runsOfA(t, s, 0)
}

func TestAServiceLostLosesItsRunsAndColonyIsLookedAtAgain(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	var heard told
	defer s.colony.Subscribe(heard.record)()
	s.colony.Watch("env-a")
	s.fake.listening(t, 1)
	s.fake.publish(queue([]worksitetest.QueuedRun{{Site: "env-a", Command: "test"}}, nil))
	runsOfA(t, s, 1)

	s.fake.end(fmt.Errorf("%w: the stream of the events ended", colony.ErrUnreachable))

	runsOfA(t, s, 0)
	s.fake.listening(t, 1)
	versions, _ := s.fake.calls()
	assert.Equal(t, 2, versions, "the service may have changed")
	assert.Equal(t, 2, heard.count(), "told the runs came, then went")
}

func TestTheEventsAreLeftOnceNothingIsWatched(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.colony.Watch("env-a")
	s.colony.Watch("env-b")
	s.fake.listening(t, 1)
	s.fake.publish(queue([]worksitetest.QueuedRun{{Site: "env-a", Command: "test"}}, nil))
	runsOfA(t, s, 1)

	s.colony.Unwatch("env-b")
	assert.Equal(t, 1, s.fake.listening(t, 1), "env-a is still watched")
	s.colony.Unwatch("env-a")
	s.fake.listening(t, 0)

	s.colony.Watch("env-a")
	assert.Equal(t, 2, s.fake.listening(t, 1))
	assert.Empty(t, s.colony.Of("env-a").Runs, "what the events told is forgotten: some were missed")
}

func TestAColonyNotUsableIsNotFollowedUntilItIs(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.version.Environments = false })
	s.colony.Watch("env-a")
	require.Eventually(t, func() bool {
		versions, _ := s.fake.calls()
		return versions == 1
	}, timeout, time.Millisecond)

	s.fake.set(func(f *fakeColony) { f.version.Environments = true })
	s.clock.advance(colony.DefaultRetryAfter)

	s.fake.listening(t, 1)
}

func TestASubscriptionThatFailsIsTriedAgain(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) {
		f.failNext["Events"] = fmt.Errorf("%w: SOMETHING_FAILED", colony.ErrIncompatibleAPI)
	})

	s.colony.Watch("env-a")

	s.fake.listening(t, 1)
	versions, _ := s.fake.calls()
	assert.Equal(t, 2, versions, "a service that changed its API is looked at again")
}

func TestCloseStopsFollowingTheEvents(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.colony.Watch("env-a")
	s.fake.listening(t, 1)

	s.colony.Close()

	s.fake.listening(t, 0)
	s.colony.Watch("env-b")
	s.colony.Close()
	assert.Equal(t, 1, s.fake.listening(t, 0), "a closed activity follows nothing")
}

func TestTheActivityLogsNoTextOfAnError(t *testing.T) {
	t.Parallel()
	var logs bytes.Buffer
	var mu sync.Mutex
	s := newSetupLogged(t, zerolog.New(&lockedWriter{w: &logs, mu: &mu}))
	s.fake.set(func(f *fakeColony) {
		f.failNext["Events"] = fmt.Errorf("dial /Users/someone/.colony/colony.sock: %w", errSomething)
	})
	s.colony.Watch("env-a")
	s.fake.listening(t, 1)

	s.fake.end(fmt.Errorf("%w: the service on /Users/someone/.colony/colony.sock went away", colony.ErrUnreachable))
	s.fake.listening(t, 1)
	s.colony.Close()

	mu.Lock()
	defer mu.Unlock()
	assert.NotContains(t, logs.String(), "/Users/someone")
	assert.Contains(t, logs.String(), `"code":"COLONY_EVENTS_FAILED"`)
	assert.Contains(t, logs.String(), `"code":"COLONY_UNREACHABLE"`)
}

// lockedWriter writes under a lock the test reads under.
type lockedWriter struct {
	w  *bytes.Buffer
	mu *sync.Mutex
}

func (l *lockedWriter) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.w.Write(p) //nolint:wrapcheck // a buffer
}
