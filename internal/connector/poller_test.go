package connector_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sync"
	"testing"
	"testing/synctest"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/connector"
)

var (
	repo   = connector.RepoRef{Host: "github.com", Owner: "hubloo", Name: "hubloo"}
	target = connector.Target{Repo: repo, Branch: "feat/x", Credential: connector.NewCredential("tok")}
	open   = &connector.PullRequest{Number: 7, Title: "Add x", URL: "https://github.com/hubloo/hubloo/pull/7", State: connector.PullRequestOpen, HeadSHA: "abc", BaseBranch: "main"}
	run    = connector.Check{Name: "test", Status: connector.CheckRunning}
	pass   = connector.Check{Name: "test", Status: connector.CheckSuccess, Duration: time.Minute}
)

// harness runs a poller over a fake connector on a fake clock, inside a synctest bubble so that
// synctest.Wait lets every goroutine of the poller settle before the test looks.
type harness struct {
	t       *testing.T
	conn    *fake
	clock   *clock
	poller  connector.Poller
	mu      sync.Mutex
	updates []connector.Update
}

func newHarness(t *testing.T) *harness {
	t.Helper()
	h := &harness{t: t, conn: &fake{id: "github", hosts: []string{"github.com"}}, clock: newClock()}
	h.poller = connector.NewPollerWithClock(connector.NewRegistry(h.conn), zerolog.Nop(), h.clock)
	h.poller.Subscribe(func(u connector.Update) {
		h.mu.Lock()
		defer h.mu.Unlock()
		h.updates = append(h.updates, u)
	})
	t.Cleanup(h.poller.Close)
	return h
}

func (h *harness) advance(d time.Duration) {
	h.clock.Advance(d)
	synctest.Wait()
}

func (h *harness) pulls() int {
	pulls, _ := h.conn.requests()
	return pulls
}

func (h *harness) published() []connector.Update {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]connector.Update(nil), h.updates...)
}

func (h *harness) watch() {
	require.NoError(h.t, h.poller.Watch(target))
	synctest.Wait()
}

func TestPollerRefreshesEvery15sWhileChecksRunInFocus(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		h.poller.SetFocus(target, true) // unknown yet: ignored
		h.watch()
		h.poller.SetFocus(target, true)
		synctest.Wait()
		require.Equal(t, 1, h.pulls())

		h.advance(14 * time.Second)
		assert.Equal(t, 1, h.pulls())
		h.advance(time.Second)
		assert.Equal(t, 2, h.pulls())
		h.advance(15 * time.Second)
		assert.Equal(t, 3, h.pulls())
		_, reads := h.conn.requests()
		assert.Equal(t, 3, reads)
	})
}

func TestPollerRefreshesEvery60sOutOfFocus(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		h.watch()

		h.advance(59 * time.Second)
		assert.Equal(t, 1, h.pulls())
		h.advance(time.Second)
		assert.Equal(t, 2, h.pulls())
	})
}

func TestPollerRefreshesAtOnceWhenFocusedPastTheQuickPace(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		h.watch()
		h.advance(20 * time.Second)
		require.Equal(t, 1, h.pulls())

		h.poller.SetFocus(target, true)
		synctest.Wait()
		assert.Equal(t, 2, h.pulls())

		h.poller.SetFocus(target, false)
		synctest.Wait()
		h.advance(59 * time.Second)
		assert.Equal(t, 2, h.pulls())
		h.advance(time.Second)
		assert.Equal(t, 3, h.pulls())
	})
}

func TestPollerSlowsDownOnceChecksFinish(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		h.watch()
		h.poller.SetFocus(target, true)
		synctest.Wait()
		h.conn.set(open, pass)

		h.advance(15 * time.Second)
		require.Equal(t, 2, h.pulls())
		h.advance(45 * time.Second)
		assert.Equal(t, 2, h.pulls())
		h.advance(15 * time.Second)
		assert.Equal(t, 3, h.pulls())
	})
}

func TestPollerPublishesOnlyChanges(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		h.watch()
		h.advance(time.Minute)
		require.Equal(t, 2, h.pulls())
		require.Len(t, h.published(), 1)

		h.conn.set(open, pass)
		h.advance(time.Minute)

		updates := h.published()
		require.Len(t, updates, 2)
		assert.Equal(t, target, updates[0].Target)
		assert.Equal(t, open, updates[0].PullRequest)
		assert.Equal(t, []connector.Check{run}, updates[0].Checks.Checks)
		assert.Equal(t, []connector.Check{pass}, updates[1].Checks.Checks)
	})
}

func TestPollerPublishesAChangeOfTheOverallStatusAlone(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, pass)
		h.conn.mu.Lock()
		h.conn.checks.Total, h.conn.checks.Overall = 101, connector.CheckRunning
		h.conn.mu.Unlock()
		h.watch()
		h.poller.SetFocus(target, true)
		synctest.Wait()

		h.advance(connector.FocusedInterval)
		require.Equal(t, 2, h.pulls(), "running beyond the listed checks keeps the quick pace")
		h.conn.mu.Lock()
		h.conn.checks.Overall = connector.CheckFailure
		h.conn.mu.Unlock()
		h.advance(connector.FocusedInterval)

		updates := h.published()
		require.Len(t, updates, 2)
		assert.Equal(t, connector.CheckFailure, updates[1].Checks.Status())
		assert.Equal(t, updates[0].Checks.Checks, updates[1].Checks.Checks, "only the overall status changed")
		h.advance(connector.FocusedInterval)
		assert.Equal(t, 3, h.pulls(), "a failure leaves the quick pace")
	})
}

func TestPollerStopsOnceMergedUntilPoked(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		merged := *open
		merged.State = connector.PullRequestMerged
		h.conn.set(&merged, pass)
		h.watch()

		h.advance(time.Hour)
		require.Equal(t, 1, h.pulls())

		h.poller.Poke(target)
		synctest.Wait()
		assert.Equal(t, 2, h.pulls())
		assert.Len(t, h.published(), 1)
	})
}

func TestPollerWaitsForAPullRequestAtASlowPace(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.watch()
		require.Equal(t, 1, h.pulls())
		assert.Empty(t, h.published(), "nothing to show, nothing published")
		_, reads := h.conn.requests()
		assert.Zero(t, reads, "no pull request, no head commit to read the checks of")
		h.advance(4*time.Minute + 59*time.Second)
		assert.Equal(t, 1, h.pulls())
		h.advance(time.Second)
		assert.Equal(t, 2, h.pulls())

		h.conn.set(open, run)
		h.poller.Poke(target)
		synctest.Wait()
		assert.Equal(t, 3, h.pulls())
		assert.Len(t, h.published(), 1)

		h.advance(time.Minute)
		assert.Equal(t, 4, h.pulls())
	})
}

func TestPollerWaitsForTheResetWhenRateLimited(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.fail(&connector.RateLimitError{Reset: h.clock.Now().Add(10 * time.Minute)}, nil)
		h.watch()

		h.conn.fail(nil, nil)
		h.advance(9 * time.Minute)
		assert.Equal(t, 1, h.pulls())
		h.advance(time.Minute)
		assert.Equal(t, 2, h.pulls())
	})
}

func TestPollerStopsOnARefusedCredential(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.fail(connector.ErrUnauthorized, nil)
		h.watch()

		h.advance(time.Hour)

		assert.Equal(t, 1, h.pulls())
		updates := h.published()
		require.Len(t, updates, 1, "the app learns why the watch stopped")
		require.ErrorIs(t, updates[0].Problem, connector.ErrUnauthorized)
		assert.Nil(t, updates[0].PullRequest)
	})
}

func TestPollerRetriesAfterAnErrorAtTheIdlePace(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		h.watch()
		h.conn.fail(nil, errors.New("connection reset"))
		h.advance(time.Minute)
		h.advance(time.Minute)

		h.conn.fail(&connector.RateLimitError{Reset: h.clock.Now()}, nil)
		h.advance(time.Minute)
		h.conn.fail(nil, nil)
		h.advance(time.Minute)

		assert.Equal(t, 5, h.pulls())
		updates := h.published()
		require.Len(t, updates, 4, "a problem is published once, and once more when it ends")
		require.NoError(t, updates[0].Problem)
		require.ErrorIs(t, updates[1].Problem, connector.ErrUnavailable)
		assert.Equal(t, open, updates[1].PullRequest, "what the last refresh read stays")
		require.ErrorIs(t, updates[2].Problem, connector.ErrRateLimited)
		require.NoError(t, updates[3].Problem)
		assert.Equal(t, updates[0], updates[3])
	})
}

func TestPollerUnwatchAndUnsubscribe(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		var other int
		unsubscribe := h.poller.Subscribe(func(connector.Update) { other++ })
		unsubscribe()
		h.watch()
		require.NoError(t, h.poller.Watch(target), "watching twice watches once")

		h.poller.Unwatch(target)
		h.poller.Unwatch(target)
		h.poller.Poke(target)
		h.advance(time.Hour)

		assert.Equal(t, 1, h.pulls())
		assert.Zero(t, other)
	})
}

func TestPollerDropsARefreshFinishingAfterUnwatch(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.set(open, run)
		gate := make(chan struct{})
		h.conn.mu.Lock()
		h.conn.gate = gate
		h.conn.mu.Unlock()
		require.NoError(t, h.poller.Watch(target))
		synctest.Wait()

		h.poller.Unwatch(target)
		close(gate)
		synctest.Wait()

		assert.Equal(t, 1, h.pulls())
		assert.Empty(t, h.published())
	})
}

func TestPollerWithoutChecksPublishesThePullRequest(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		conn := &pullsOnly{pr: open}
		p := connector.NewPollerWithClock(connector.NewRegistry(conn), zerolog.Nop(), newClock())
		defer p.Close()
		got := make(chan connector.Update, 1)
		p.Subscribe(func(u connector.Update) { got <- u })

		require.NoError(t, p.Watch(connector.Target{Repo: connector.RepoRef{Host: "bare.example", Owner: "o", Name: "r"}}))

		update := <-got
		assert.Equal(t, open, update.PullRequest)
		assert.Empty(t, update.Checks.Checks)
	})
}

func TestPollerWatchRefusals(t *testing.T) {
	p := connector.NewPoller(connector.NewRegistry(bare{}), zerolog.Nop())

	require.ErrorIs(t, p.Watch(target), connector.ErrNoConnector)
	require.ErrorIs(t, p.Watch(connector.Target{Repo: connector.RepoRef{Host: "bare.example", Owner: "o", Name: "r"}}), connector.ErrUnsupported)
	p.Close()

	closed := connector.NewPoller(connector.NewRegistry(&fake{id: "github", hosts: []string{"github.com"}}), zerolog.Nop())
	closed.Close()
	require.ErrorIs(t, closed.Watch(target), connector.ErrClosed)
}

func TestATargetNeverPrintsItsCredential(t *testing.T) {
	encoded, err := json.Marshal(target)
	require.NoError(t, err)

	for _, printed := range []string{fmt.Sprintf("%v %+v %#v", target, target, target), string(encoded)} {
		assert.NotContains(t, printed, "tok}")
		assert.Contains(t, printed, "[credential]")
	}
}

func TestUpdateEqual(t *testing.T) {
	base := connector.Update{Target: target, PullRequest: open, Checks: connector.CheckSummary{Provider: "CI", Checks: []connector.Check{run}}}
	other := *open
	other.Title = "Renamed"

	same := base
	same.PullRequest = new(*open)
	assert.True(t, base.Equal(same))
	assert.True(t, connector.Update{}.Equal(connector.Update{Checks: connector.CheckSummary{Checks: []connector.Check{}}}))
	assert.False(t, base.Equal(connector.Update{Target: target, Checks: base.Checks}))
	assert.False(t, base.Equal(connector.Update{Target: target, PullRequest: &other, Checks: base.Checks}))
	assert.False(t, base.Equal(connector.Update{Target: target, PullRequest: open}))
	assert.False(t, base.Equal(connector.Update{PullRequest: open, Checks: base.Checks}))
	problem := base
	problem.Problem = connector.ErrUnavailable
	assert.False(t, base.Equal(problem))
	total := base
	total.Checks.Total = 101
	assert.False(t, base.Equal(total))
	overall := base
	overall.Checks.Overall = connector.CheckFailure
	assert.False(t, base.Equal(overall))
}

func TestModuleProvidesTheRegistryAndClosesThePoller(t *testing.T) {
	var registry connector.Registry
	var poller connector.Poller
	app := fxtest.New(t,
		fx.Supply(config.Config{}, zerolog.Nop()),
		fx.Provide(fx.Annotate(func() connector.Connector { return &fake{id: "github", hosts: []string{"github.com"}} },
			fx.ResultTags(connector.Group))),
		connector.Module,
		fx.Populate(&registry, &poller),
	)
	app.RequireStart()

	c, err := registry.For(repo)
	require.NoError(t, err)
	assert.Equal(t, connector.ID("github"), c.ID())
	app.RequireStop()
	require.ErrorIs(t, poller.Watch(target), connector.ErrClosed)
}

func TestSystemClock(t *testing.T) {
	c := connector.SystemClock()
	before := time.Now()

	assert.False(t, c.Now().Before(before))
	assert.False(t, (<-c.After(time.Millisecond)).Before(before))
}

func TestPollerKeepsTheIdlePaceWhenTheResetIsNear(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHarness(t)
		h.conn.fail(&connector.RateLimitError{Reset: h.clock.Now().Add(10 * time.Second)}, nil)
		h.watch()

		h.advance(59 * time.Second)
		assert.Equal(t, 1, h.pulls())
		h.advance(time.Second)
		assert.Equal(t, 2, h.pulls())
	})
}

// pullsOnly is a connector holding pull requests but no checks.
type pullsOnly struct {
	bare
	pr *connector.PullRequest
}

func (p *pullsOnly) Capabilities() []connector.Capability {
	return []connector.Capability{connector.CapabilityPullRequests}
}

func (p *pullsOnly) ForBranch(context.Context, connector.Credential, connector.RepoRef, string) (*connector.PullRequest, error) {
	return p.pr, nil
}

func (f *fake) set(pr *connector.PullRequest, checks ...connector.Check) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.pr = pr
	f.checks = connector.CheckSummary{Provider: "CI", Checks: checks}
}

func (f *fake) fail(prErr, chkErr error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.prErr, f.chkErr = prErr, chkErr
}

func (f *fake) requests() (pulls, reads int) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.pulls, f.reads
}
