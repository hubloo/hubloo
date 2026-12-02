package claudecode

import (
	"slices"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// The messages of the user of the fixtures of an agent resumed after a crash, which a background
// task of the agent before it outlived.
const (
	resumedPrompt    = "c0000000-0000-4000-8000-0000000000a1"
	resumedDuplicate = "c0000000-0000-4000-8000-0000000000d1"
)

// resumed is a translator of an agent resumed and ready, given the message of the user key.
func resumed(t *testing.T, key, text string) (*translator, *hubloov1.Item) {
	t.Helper()
	tr, _ := newTestTranslator()
	tr.started()
	tr.event(&runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{}}})
	updates, ok := tr.userSent(key, key, text)
	require.True(t, ok)
	items := upserts(updates)
	require.Len(t, items, 1)
	return tr, items[0]
}

// turnsEnded returns the items of the ends of turns among the updates.
func turnsEnded(updates []executor.Update) []*hubloov1.TurnEnded {
	var out []*hubloov1.TurnEnded
	for _, it := range final(updates) {
		if ended := it.GetTurnEnded(); ended != nil {
			out = append(out, ended)
		}
	}
	return out
}

func TestATurnTheResumedAgentRunsOnItsOwnLeavesTheTurnOfTheMessageToCome(t *testing.T) {
	tr, prompt := resumed(t, resumedPrompt, "Are you still there?")

	updates := feed(t, tr, "resumed_notification.jsonl")

	ended := ofType[executor.TurnEnded](updates)
	require.Len(t, ended, 1, "the turn of the message ends once, with its own result")
	answered := slices.IndexFunc(updates, func(u executor.Update) bool {
		up, ok := u.(executor.ItemUpserted)
		return ok && up.Item.GetAgentText().GetText() == "Still here."
	})
	end := slices.IndexFunc(updates, func(u executor.Update) bool { _, ok := u.(executor.TurnEnded); return ok })
	assert.Greater(t, end, answered, "the turn ends after the answer to the message")
	items := turnsEnded(updates)
	require.Len(t, items, 1, "the turn of the agent that called no model shows nothing")
	assert.Equal(t, int64(120), items[0].GetInputTokens())
	assert.Equal(t, []hubloov1.SessionState{hubloov1.SessionState_SESSION_STATE_WAITING}, states(updates),
		"the session waits for the user only once the message was answered")
	assert.Equal(t, []executor.Taken{{ItemIDs: []string{prompt.GetId()}}}, ofType[executor.Taken](updates))
}

func TestAMessageTheResumedAgentLetGoIsGivenBack(t *testing.T) {
	tr, prompt := resumed(t, resumedDuplicate, "And now?")

	updates := feed(t, tr, "resumed_duplicate.jsonl")

	assert.Empty(t, ofType[executor.TurnEnded](updates))
	assert.Empty(t, ofType[executor.Taken](updates), "the agent never took the message")
	assert.Empty(t, upserts(updates))
	assert.Empty(t, states(updates))

	dropped := tr.event(&runnerv1.Event{Event: &runnerv1.Event_MessageDropped{MessageDropped: &runnerv1.MessageDropped{
		MessageId: resumedDuplicate,
	}}})

	assert.Equal(t, []executor.Untaken{{ClientMessageID: resumedDuplicate, ItemID: prompt.GetId(), Text: "And now?"}},
		ofType[executor.Untaken](dropped))
	assert.Equal(t, []hubloov1.SessionState{hubloov1.SessionState_SESSION_STATE_WAITING}, states(dropped))
}

func TestATurnTheAgentRunsOnItsOwnWhileNothingWaitsEndsAsAnyOther(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"result","subtype":"success","num_turns":1,"duration_ms":10,` +
		`"usage":{"input_tokens":9,"output_tokens":3},"user_message_uuids":["c1"]}`))

	updates := tr.event(agentEvent(`{"type":"result","subtype":"success","num_turns":1,"duration_ms":900,` +
		`"usage":{"input_tokens":40,"output_tokens":6},"origin":{"kind":"task-notification"}}`))

	require.Len(t, ofType[executor.TurnEnded](updates), 1)
	items := turnsEnded(updates)
	require.Len(t, items, 1)
	assert.Equal(t, int64(40), items[0].GetInputTokens())
}

func TestATurnTheAgentRunsOnItsOwnWhileAMessageWaitsShowsWhatItUsed(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"result","subtype":"success","num_turns":2,"duration_ms":1500,` +
		`"usage":{"input_tokens":70,"output_tokens":12},"origin":{"kind":"task-notification"}}`))

	assert.Empty(t, ofType[executor.TurnEnded](updates), "the turn of the message goes on")
	assert.Empty(t, ofType[executor.Taken](updates))
	assert.Empty(t, states(updates))
	items := turnsEnded(updates)
	require.Len(t, items, 1)
	assert.Equal(t, int64(70), items[0].GetInputTokens())
}

func TestAResultOfTheUserOrThatNamesTheMessageEndsItsTurn(t *testing.T) {
	for name, result := range map[string]string{
		"of the user":      `"origin":{"kind":"human"}`,
		"of no origin":     `"num_turns":1`,
		"naming a message": `"origin":{"kind":"task-notification"},"user_message_uuids":["c1"]`,
		"of an odd origin": `"origin":"task-notification"`,
	} {
		t.Run(name, func(t *testing.T) {
			tr, _ := busy(t)

			updates := tr.event(agentEvent(`{"type":"result","subtype":"success",` + result + `}`))

			assert.Len(t, ofType[executor.TurnEnded](updates), 1)
		})
	}
}
