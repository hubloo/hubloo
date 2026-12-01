package inspector_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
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

// imported keeps a session imported from the conversation executorID of the history, with its
// items, follows it, and returns its identifier.
func (e *env) imported(t *testing.T, executorID string, items ...*hubloov1.Item) string {
	t.Helper()
	s := e.kept(t, "", items...)
	require.NoError(t, e.store.WithTx(t.Context(), func(ctx context.Context, tx store.Tx) error {
		return tx.Sessions().SetExecutorSessionID(ctx, e.owner, s.GetId(), executorID)
	}))
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, s))
	return s.GetId()
}

func TestAnImportedSessionReadsItsContextFromTheConversationOfTheExecutor(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.conversations.put(history.Conversation{ID: "conv-1", ContextTokens: 50_000, Model: "claude-opus-4-5"})
	e.conversations.put(history.Conversation{ID: "conv-2", ContextTokens: 300_000, Model: "claude-sonnet-4-5"})
	small := e.imported(t, "conv-1", &hubloov1.Item{Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "hi"}}})
	large := e.imported(t, "conv-2")

	e.inspector.View(small, true)
	e.inspector.View(large, true)

	require.Eventually(t, func() bool {
		return e.module(t, small, "context") != nil && e.module(t, large, "context") != nil
	}, 5*time.Second, 10*time.Millisecond)
	assert.Contains(t, e.shown(t, small, "context"), "fraction:0.25", "the window guessed from the model")
	assert.Contains(t, e.shown(t, large, "context"), "fraction:0.3", "a context past 200 000 tokens fits a million only")
}

func TestATurnEndedInTheServiceWinsOverTheConversationOfTheExecutor(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.conversations.put(history.Conversation{ID: "conv-1", ContextTokens: 150_000})
	id := e.imported(t, "conv-1", turn(&hubloov1.TurnEnded{ContextTokens: 50_000, ContextWindow: 200_000}, ""))

	e.inspector.View(id, true)

	require.Eventually(t, func() bool { return e.module(t, id, "context") != nil }, 5*time.Second, 10*time.Millisecond)
	assert.Contains(t, e.shown(t, id, "context"), "fraction:0.25")
}

func TestAnImportedSessionWhoseConversationIsGoneOrUnreadableShowsNoContext(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	gone := e.imported(t, "conv-gone")
	e.conversations.put(history.Conversation{ID: "conv-1", ContextTokens: 50_000})
	unreadable := e.imported(t, "conv-1")
	e.tracker.send(gitOn(gone, "feat/login"))
	e.tracker.send(gitOn(unreadable, "feat/login"))
	e.conversations.fail("conv-1")

	e.inspector.View(gone, true)
	e.inspector.View(unreadable, true)
	require.Eventually(t, func() bool { return len(e.conversations.asked()) == 2 }, 5*time.Second, 10*time.Millisecond)
	e.inspector.Close()

	assert.ElementsMatch(t, []string{"conv-gone", "conv-1"}, e.conversations.asked(), "both conversations were read")
	assert.Empty(t, e.shown(t, gone, "context"))
	assert.Nil(t, e.module(t, unreadable, "context"), "a read that fails leaves the context as the app holds it")
	assert.NotEmpty(t, e.shown(t, unreadable, "git"))
}
