package sessionservice_test

import (
	"testing"

	"github.com/rs/zerolog"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

// importedSession stores a session as an import does: the items of the session's own agent, then
// those of a sub-agent.
func importedSession(t *testing.T, e *env) string {
	t.Helper()
	s := sessiontest.Full()
	require.NoError(t, e.sessions.Create(t.Context(), e.owner, s))
	items := itemsqlite.New(e.db, zerolog.Nop())
	for _, text := range []string{"main 1", "main 2"} {
		require.NoError(t, items.Upsert(t.Context(), e.owner, itemtest.Text(s.GetId(), text)))
	}
	for _, text := range []string{"sub 1", "sub 2", "sub 3"} {
		require.NoError(t, items.Upsert(t.Context(), e.owner, itemtest.Agent(s.GetId(), "toolu_1", text)))
	}
	return s.GetId()
}

func TestListItemsPagesTheAgentOfItsScope(t *testing.T) {
	e := newEnv(t)
	sessionID := importedSession(t, e)

	all, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID, Limit: 2})
	require.NoError(t, err)
	assert.Equal(t, []string{"sub 2", "sub 3"}, texts(all.GetItems()), "no scope reads every agent")
	assert.True(t, all.GetHasMore())

	main, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{
		SessionId: sessionID, Limit: 2, AgentScope: hubloov1.AgentScope_AGENT_SCOPE_MAIN, AgentId: "toolu_1",
	})
	require.NoError(t, err)
	assert.Equal(t, []string{"main 1", "main 2"}, texts(main.GetItems()), "the agent_id of another scope is not read")
	assert.False(t, main.GetHasMore())

	sub, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{
		SessionId: sessionID, Limit: 2, AgentScope: hubloov1.AgentScope_AGENT_SCOPE_AGENT, AgentId: "toolu_1",
	})
	require.NoError(t, err)
	assert.Equal(t, []string{"sub 2", "sub 3"}, texts(sub.GetItems()))
	assert.True(t, sub.GetHasMore())
	older, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{
		SessionId: sessionID, Before: sub.GetItems()[0].GetPosition(), Limit: 2,
		AgentScope: hubloov1.AgentScope_AGENT_SCOPE_AGENT, AgentId: "toolu_1",
	})
	require.NoError(t, err)
	assert.Equal(t, []string{"sub 1"}, texts(older.GetItems()))
	assert.False(t, older.GetHasMore())

	unknown, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{
		SessionId: sessionID, Limit: 2, AgentScope: hubloov1.AgentScope(99),
	})
	require.NoError(t, err)
	assert.Equal(t, texts(all.GetItems()), texts(unknown.GetItems()), "a scope of a later app reads every agent")
}

func TestListItemsRefusesTheScopeOfASubAgentWithoutOne(t *testing.T) {
	e := newEnv(t)
	sessionID := importedSession(t, e)

	_, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{
		SessionId: sessionID, AgentScope: hubloov1.AgentScope_AGENT_SCOPE_AGENT,
	})

	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
}

func TestListItemsOfOneAgentStaysWithinTheUser(t *testing.T) {
	e := newEnv(t)
	sessionID := importedSession(t, e)
	other, err := e.users.Create(t.Context(), "other")
	require.NoError(t, err)

	for _, req := range []*hubloov1.ListItemsRequest{
		{SessionId: sessionID, AgentScope: hubloov1.AgentScope_AGENT_SCOPE_MAIN},
		{SessionId: sessionID, AgentScope: hubloov1.AgentScope_AGENT_SCOPE_AGENT, AgentId: "toolu_1"},
	} {
		_, err := e.service.ListItems(t.Context(), other.ID, req)
		require.ErrorIs(t, err, session.ErrNotFound)
	}
}

// answer is the answer of the agent the executor names exec_1, holding text.
func answer(text string) executor.ItemUpserted {
	return executor.ItemUpserted{Item: &hubloov1.Item{
		Id: "exec_1", Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: text}},
	}}
}

// textDelta is text the agent writes into the answer the executor names exec_1.
func textDelta(text string) executor.Live {
	return executor.Live{Event: &hubloov1.LiveEvent{Change: &hubloov1.LiveEvent_TextDelta{
		TextDelta: &hubloov1.TextDelta{ItemId: "exec_1", Text: text},
	}}}
}

func isTextDelta(f *hubloov1.ServerFrame) bool { return f.GetLive().GetTextDelta() != nil }

// answers returns the texts of the answers of a page of the session's own agent.
func answers(t *testing.T, e *env, sessionID string) []string {
	t.Helper()
	page, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{
		SessionId: sessionID, AgentScope: hubloov1.AgentScope_AGENT_SCOPE_MAIN,
	})
	require.NoError(t, err)
	var out []string
	for _, it := range page.GetItems() {
		if it.GetAgentText() != nil {
			out = append(out, it.GetAgentText().GetText())
		}
	}
	return out
}

func TestListItemsGivesAnAnswerTheTextStreamedIntoItSoFar(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	run.emit(answer(""), textDelta("Hello"), textDelta(" world"))
	e.frame(t, isTextDelta)
	e.frame(t, isTextDelta)
	assert.Equal(t, []string{"Hello world"}, answers(t, e, s.GetId()))

	run.emit(answer("Hello world"), textDelta("!"))
	assert.Equal(t, int64(11), e.frame(t, isTextDelta).GetLive().GetTextDelta().GetOffset())
	assert.Equal(t, []string{"Hello world!"}, answers(t, e, s.GetId()), "the text streamed follows the text kept")

	run.emit(answer("Hello world!"))
	e.frame(t, isItem)
	assert.Equal(t, []string{"Hello world!"}, answers(t, e, s.GetId()), "the text kept holds what was streamed")
}
