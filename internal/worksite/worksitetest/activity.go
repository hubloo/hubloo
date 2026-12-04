package worksitetest

import (
	"slices"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/worksite"
)

// waitFor bounds what the contract waits for the activity to learn.
const waitFor = 10 * time.Second

// ActivityHarness is an activity under test and the queue of the machine it follows.
type ActivityHarness struct {
	// Activity is the activity under test.
	Activity worksite.Activity
	// Queue makes the whole queue of the machine what running and waiting say: the runs that run,
	// in the order they started, then those that wait, in the order they will start. A site is
	// watched when it is called; it returns once the activity may learn the queue.
	Queue func(t *testing.T, running, waiting []QueuedRun)
}

// QueuedRun is a run the queue of the machine holds for a site.
type QueuedRun struct {
	// Site is the name of the site the run belongs to.
	Site string
	// Command is its command.
	Command string
}

// RunActivity checks that the activities open returns tell what runs in the sites watched, and
// only in those, the way every activity must.
func RunActivity(t *testing.T, open func(t *testing.T) ActivityHarness) {
	t.Helper()
	tests := map[string]func(*testing.T, ActivityHarness){
		"a watched site shows its runs":                         watchedRuns,
		"a site not watched shows nothing":                      notWatched,
		"the subscribers hear of the sites watched":             subscribersTold,
		"a site watched twice is followed until both let it go": watchedTwice,
		"a subscriber that left hears nothing":                  unsubscribed,
	}
	for name, test := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			test(t, open(t))
		})
	}
}

// commands returns the runs of a site as command, running or waiting and place, for a comparison.
func commands(activity worksite.SiteActivity) []string {
	var out []string
	for _, r := range activity.Runs {
		switch {
		case r.Waiting:
			out = append(out, r.Command+" waits #"+strconv.Itoa(r.Place))
		default:
			out = append(out, r.Command+" runs")
		}
	}
	return out
}

// eventuallyRuns waits until the site shows the runs want.
func eventuallyRuns(t *testing.T, h ActivityHarness, site string, want []string) {
	t.Helper()
	require.EventuallyWithT(t, func(c *assert.CollectT) {
		assert.Equal(c, want, commands(h.Activity.Of(site)))
	}, waitFor, 5*time.Millisecond)
}

func watchedRuns(t *testing.T, h ActivityHarness) {
	h.Activity.Watch("env-a")
	t.Cleanup(func() { h.Activity.Unwatch("env-a") })

	h.Queue(t,
		[]QueuedRun{{Site: "env-a", Command: "test"}, {Site: "env-b", Command: "test"}},
		[]QueuedRun{{Site: "env-b", Command: "lint"}, {Site: "env-a", Command: "build"}})

	eventuallyRuns(t, h, "env-a", []string{"test runs", "build waits #2"})
	for _, r := range h.Activity.Of("env-a").Runs {
		assert.NotEmpty(t, r.ID)
		if r.Waiting {
			assert.True(t, r.Since.IsZero(), "a run that waits has not started")
		}
	}

	h.Queue(t, nil, []QueuedRun{{Site: "env-a", Command: "build"}})
	eventuallyRuns(t, h, "env-a", []string{"build waits #1"})
}

func notWatched(t *testing.T, h ActivityHarness) {
	assert.Empty(t, h.Activity.Of("env-a").Runs, "before anything is watched")
	h.Activity.Watch("env-b")
	t.Cleanup(func() { h.Activity.Unwatch("env-b") })

	h.Queue(t, []QueuedRun{{Site: "env-a", Command: "test"}, {Site: "env-b", Command: "lint"}}, nil)

	eventuallyRuns(t, h, "env-b", []string{"lint runs"})
	assert.Empty(t, h.Activity.Of("env-a").Runs)
}

// heard records the sites a subscriber is told of.
type heard struct {
	mu    sync.Mutex
	sites []string
}

func (h *heard) record(site string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sites = append(h.sites, site)
}

func (h *heard) got() []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return slices.Clone(h.sites)
}

func subscribersTold(t *testing.T, h ActivityHarness) {
	var told heard
	unsubscribe := h.Activity.Subscribe(told.record)
	t.Cleanup(unsubscribe)
	h.Activity.Watch("env-a")
	t.Cleanup(func() { h.Activity.Unwatch("env-a") })

	h.Queue(t, []QueuedRun{{Site: "env-b", Command: "lint"}, {Site: "env-a", Command: "test"}}, nil)

	require.EventuallyWithT(t, func(c *assert.CollectT) {
		assert.Contains(c, told.got(), "env-a")
	}, waitFor, 5*time.Millisecond)
	assert.NotContains(t, told.got(), "env-b", "a site not watched is never told")
}

func watchedTwice(t *testing.T, h ActivityHarness) {
	h.Activity.Watch("env-a")
	h.Activity.Watch("env-a")
	h.Activity.Watch("env-b")
	t.Cleanup(func() { h.Activity.Unwatch("env-b") })

	h.Activity.Unwatch("env-a")
	h.Queue(t, []QueuedRun{{Site: "env-a", Command: "test"}}, nil)

	eventuallyRuns(t, h, "env-a", []string{"test runs"})
	h.Activity.Unwatch("env-a")
	assert.Empty(t, h.Activity.Of("env-a").Runs, "let go by both")
	h.Activity.Unwatch("env-a")
	assert.Empty(t, h.Activity.Of("env-a").Runs, "an Unwatch too many changes nothing")
}

func unsubscribed(t *testing.T, h ActivityHarness) {
	var left, stayed heard
	h.Activity.Subscribe(left.record)()
	t.Cleanup(h.Activity.Subscribe(stayed.record))
	h.Activity.Watch("env-a")
	t.Cleanup(func() { h.Activity.Unwatch("env-a") })

	h.Queue(t, []QueuedRun{{Site: "env-a", Command: "test"}}, nil)

	require.EventuallyWithT(t, func(c *assert.CollectT) {
		assert.Contains(c, stayed.got(), "env-a")
	}, waitFor, 5*time.Millisecond)
	assert.Empty(t, left.got())
}
