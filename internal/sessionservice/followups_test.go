package sessionservice_test

import (
	"context"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	storesqlite "github.com/hubloo/hubloo/internal/store/sqlite"
)

func TestAForkTakesOverTheSessionTheImportMadeOfItsConversation(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	var importedID string
	run.mu.Lock()
	run.forkID = "claude-fork"
	// The import of the history sees the conversation of the fork as soon as the agent writes it,
	// before the fork is recorded.
	run.onFork = func(forkID string) {
		require.NoError(t, storesqlite.New(e.db, zerolog.Nop()).WithTx(context.Background(), func(ctx context.Context, tx store.Tx) error {
			imported := &hubloov1.Session{
				MachineId: "mch_test", Kind: sessionservice.DefaultKind, Cwd: work, Title: "Imported",
				Archived: true, Imported: true, State: hubloov1.SessionState_SESSION_STATE_WAITING,
			}
			if err := tx.Sessions().Create(ctx, e.owner, imported); err != nil {
				return err
			}
			importedID = imported.GetId()
			if err := tx.Sessions().SetExecutorSessionID(ctx, e.owner, importedID, forkID); err != nil {
				return err
			}
			if err := tx.Imports().Put(ctx, e.owner, history.ImportState{SessionID: importedID, Path: "/c.jsonl"}); err != nil {
				return err
			}
			return tx.Items().Upsert(ctx, e.owner, &hubloov1.Item{
				SessionId: importedID,
				Content:   &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{Text: "hello"}},
			})
		}))
	}
	run.mu.Unlock()

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", CommandId: "cmd_f",
	})
	require.NoError(t, err)

	fork := forked.GetSession()
	assert.Equal(t, importedID, fork.GetId(), "the fork is the session the import made")
	assert.Equal(t, s.GetId(), fork.GetForkedFromSessionId())
	assert.False(t, fork.GetArchived())
	assert.Equal(t, waiting, fork.GetState())
	assert.Equal(t, "hello", fork.GetTitle(), "named after the first message of its untitled source")
	assert.Equal(t, "opus", fork.GetSettings().GetModel())
	_, err = historysqlite.New(e.db).Get(t.Context(), e.owner, importedID)
	require.ErrorIs(t, err, history.ErrImportNotFound, "taken back from the import")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: importedID})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello"}, texts(items.GetItems()), "the items the import read, not twice")
	all, err := e.service.List(t.Context(), e.owner, &hubloov1.ListSessionsRequest{IncludeArchived: true})
	require.NoError(t, err)
	assert.Len(t, all.GetSessions(), 2)
	again, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", CommandId: "cmd_f",
	})
	require.NoError(t, err)
	assert.Equal(t, importedID, again.GetSession().GetId())
}

func TestAForkWhoseConversationAnotherSessionHoldsFails(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	other, _ := e.create(t)
	converse(t, e, run)
	run.mu.Lock()
	run.forkID = "claude-taken"
	run.mu.Unlock()
	require.NoError(t, e.sessions.SetExecutorSessionID(t.Context(), e.owner, other.GetId(), "claude-taken"))

	_, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})

	require.Error(t, err)
}

func TestARewindWhoseAgentStopsFirstFailsAndCanBeGivenAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.mu.Lock()
	run.rewindExits = true
	run.mu.Unlock()
	req := &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2", CommandId: "cmd_r"}

	_, err := e.service.Rewind(t.Context(), e.owner, req)
	require.ErrorIs(t, err, sessionservice.ErrUnavailable)

	// The command was not recorded: given again, it applies, to the agent started again.
	_, err = e.service.Rewind(t.Context(), e.owner, req)
	require.NoError(t, err)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "", ""}, texts(items.GetItems()[:4]))
}

func TestARewindWhoseWithdrawalFailsFailsAndCanBeGivenAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	_, err := e.db.ExecContext(t.Context(), `CREATE TRIGGER refuse_withdrawal BEFORE UPDATE ON items
		WHEN new.text = '' BEGIN SELECT RAISE(ABORT, 'refused'); END`)
	require.NoError(t, err)
	req := &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2", CommandId: "cmd_r"}

	_, err = e.service.Rewind(t.Context(), e.owner, req)
	require.ErrorContains(t, err, "withdraw the items the rewind dropped")

	_, err = e.db.ExecContext(t.Context(), "DROP TRIGGER refuse_withdrawal")
	require.NoError(t, err)
	_, err = e.service.Rewind(t.Context(), e.owner, req)
	require.NoError(t, err)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "", ""}, texts(items.GetItems()))
	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Len(t, run.rewinds, 2)
}

func TestAWithdrawalAfterARefusedRewindChangesNothing(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.mu.Lock()
	run.capabilityErr = executor.ErrRefused
	run.rewindRestoresNothing = true
	run.mu.Unlock()
	_, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.ErrorIs(t, err, executor.ErrRefused)

	// A Rewound the agent sends late, for a rewind nobody waits for any more, is applied all the
	// same, and blocks nothing.
	run.emit(executor.Rewound{ClientMessageID: "msg_2"}, executor.ItemUpserted{Item: agentItem("a9", "after")})

	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText().GetText() == "after" })
}
