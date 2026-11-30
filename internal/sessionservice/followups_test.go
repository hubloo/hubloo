package sessionservice_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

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
