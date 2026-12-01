package inspector_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
)

// stored keeps a session and its items in the store, as the service left them before it
// restarted, follows it, and returns its identifier.
func (e *env) stored(t *testing.T, model string, items ...*hubloov1.Item) string {
	t.Helper()
	s := e.kept(t, model, items...)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, s))
	return s.GetId()
}

// kept keeps a session and its items in the store without following it.
func (e *env) kept(t *testing.T, model string, items ...*hubloov1.Item) *hubloov1.Session {
	t.Helper()
	s := &hubloov1.Session{Cwd: "/work", Settings: &hubloov1.SessionSettings{Model: model}}
	require.NoError(t, e.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		if err := tx.Sessions().Create(ctx, e.owner, s); err != nil {
			return err
		}
		for _, it := range items {
			it.SessionId = s.GetId()
			if err := tx.Items().Upsert(ctx, e.owner, it); err != nil {
				return err
			}
		}
		return nil
	}))
	return s
}

func turn(ended *hubloov1.TurnEnded, agentID string) *hubloov1.Item {
	return &hubloov1.Item{AgentId: agentID, Content: &hubloov1.Item_TurnEnded{TurnEnded: ended}}
}

func TestABlockWhoseReportIsUnknownAfterARestartIsLeftAsTheAppHoldsIt(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)

	e.tracker.send(gitOn(ses, "feat/login"))

	assert.NotEmpty(t, e.shown(t, ses, "git"))
	for _, moduleID := range []string{"context", "limits", "tasks"} {
		assert.Nil(t, e.module(t, ses, moduleID), "%s is neither computed nor removed", moduleID)
	}
}

func TestShowingASessionReadsItsContextBackFromItsLastTurn(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	id := e.stored(t, "claude-opus-4",
		turn(&hubloov1.TurnEnded{DurationMs: 60_000, ContextTokens: 10_000, ContextWindow: 200_000}, ""),
		turn(&hubloov1.TurnEnded{DurationMs: 120_000, InputTokens: 10_000, CacheReadTokens: 40_000}, ""),
		turn(&hubloov1.TurnEnded{DurationMs: 600_000, ContextTokens: 190_000}, "toolu_1"),
	)

	e.inspector.View(id, true)

	require.Eventually(t, func() bool { return e.module(t, id, "context") != nil }, 5*time.Second, 10*time.Millisecond)
	shown := e.shown(t, id, "context")
	assert.Contains(t, shown, "fraction:0.25", "the last turn of the agent, not of a sub-agent, over the window of the model")
	assert.NotContains(t, shown, "Durée")
}

func TestASessionShownBeforeItIsFollowedReadsItsContextBackOnceFollowed(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	s := e.kept(t, "", turn(&hubloov1.TurnEnded{ContextTokens: 50_000}, ""))

	e.inspector.View(s.GetId(), true)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, s))

	require.Eventually(t, func() bool { return e.module(t, s.GetId(), "context") != nil }, 5*time.Second, 10*time.Millisecond)
	assert.Contains(t, e.shown(t, s.GetId(), "context"), "fraction:0.25")
}

func TestASessionNoLongerShownBeforeItIsFollowedReadsNothingBack(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	s := e.kept(t, "", turn(&hubloov1.TurnEnded{ContextTokens: 50_000}, ""))
	e.inspector.View(s.GetId(), true)
	e.inspector.View(s.GetId(), false)

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, s))
	e.inspector.Close()

	assert.Empty(t, e.journal(t))
}

func TestAConversationWithoutATurnEndedShowsNoContext(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	id := e.stored(t, "", &hubloov1.Item{Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "hi"}}})
	e.tracker.send(gitOn(id, "feat/login"))

	e.inspector.View(id, true)
	e.inspector.Close()

	assert.NotEmpty(t, e.shown(t, id, "git"))
	assert.Empty(t, e.shown(t, id, "context"))
}

func TestWhatTheAgentReportsWinsOverWhatIsReadBack(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	id := e.stored(t, "", turn(&hubloov1.TurnEnded{DurationMs: 60_000, ContextTokens: 10_000}, ""))
	e.inspector.Apply(t.Context(), e.owner, id, executor.Usage{ContextTokens: 100_000, ContextWindow: 1_000_000})

	e.inspector.View(id, true)

	assert.Contains(t, e.shown(t, id, "context"), "fraction:0.1")
}

func TestAWindowTheAgentDoesNotSayIsGuessedFromTheModel(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, &hubloov1.Session{
		Id: ses, Cwd: "/work", Settings: &hubloov1.SessionSettings{Model: "claude-opus-4-5[1m]"},
	}))

	e.inspector.Apply(t.Context(), e.owner, ses, executor.Usage{ContextTokens: 250_000})

	assert.Contains(t, e.shown(t, ses, "context"), "fraction:0.25")
}
