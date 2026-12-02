package claudecode_test

import (
	"bufio"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// duplicate is the message of the user of the fixture of an agent resumed after a crash, which
// holds it already: the agent killed wrote it in the conversation and never answered it.
const duplicate = "c0000000-0000-4000-8000-0000000000d1"

// fixture gives the run every message of a fixture, one per line.
func fixture(t *testing.T, h *harness, name string) {
	t.Helper()
	file, err := os.Open(filepath.Join("testdata", name))
	require.NoError(t, err)
	defer file.Close()
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		if line := strings.TrimSpace(scanner.Text()); line != "" {
			h.process.events <- agentMessage(line)
		}
	}
	require.NoError(t, scanner.Err())
}

// until returns the updates of the run up to the first of type T, included.
func until[T executor.Update](t *testing.T, h *harness) []executor.Update {
	t.Helper()
	var updates []executor.Update
	for {
		u := h.next(t)
		updates = append(updates, u)
		if _, ok := u.(T); ok {
			return updates
		}
	}
}

func TestAMessageGivenAgainGoesUnderAnIdentifierOfItsOwn(t *testing.T) {
	h := startRun(t)

	require.NoError(t, h.run.SendAgain(t.Context(), "c1", "Fix the login", nil))
	require.NoError(t, h.run.SendAgain(t.Context(), "c1", "Fix the login", nil))
	require.NoError(t, h.run.Send(t.Context(), "c1", "Fix the login", nil, false))

	up, ok := h.next(t).(executor.ItemUpserted)
	require.True(t, ok)
	assert.Equal(t, "c1", up.Item.GetUserMessage().GetClientMessageId())
	commands := h.process.sent()
	require.Len(t, commands, 1, "a message the agent has is given once")
	key := commands[0].GetSend().GetId()
	assert.NotEqual(t, "c1", key)
	assert.Regexp(t, `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`, key)
}

func TestAMessageGivenAgainIsWithdrawnByItsOwnIdentifierAndRewoundByTheOneOfTheAppFirst(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.SendAgain(t.Context(), "c1", "Fix the login", nil))
	key := h.process.sent()[0].GetSend().GetId()
	require.NoError(t, h.run.Send(t.Context(), "c2", "And the logout", nil, false))
	withdrawer, ok := h.run.(executor.Withdrawer)
	require.True(t, ok)
	rewinder, ok := h.run.(executor.Rewinder)
	require.True(t, ok)
	forker, ok := h.run.(executor.Forker)
	require.True(t, ok)

	withdrawn := call(func() error { _, err := withdrawer.Withdraw(t.Context(), "c1"); return err })
	assert.Equal(t, key, h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Withdrawn{}}).GetWithdraw().GetMessageId(),
		"the queue of the agent holds it under its own")
	require.NoError(t, <-withdrawn)
	// An agent that wrote the message first holds it under the identifier of the app, before the
	// copy given again: the cut goes before that first copy, else before the other.
	forked := call(func() error { _, err := forker.Fork(t.Context(), "c1"); return err })
	fork := h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Forked{}}).GetFork()
	require.NoError(t, <-forked)
	assert.Equal(t, "c1", fork.GetMessageId())
	assert.Equal(t, key, fork.GetAgainMessageId())
	rewound := call(func() error {
		_, err := rewinder.Rewind(t.Context(), "c1", hubloov1.RewindMode_REWIND_MODE_CONVERSATION)
		return err
	})
	rewind := h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Rewound{}}).GetRewind()
	require.NoError(t, <-rewound)
	assert.Equal(t, "c1", rewind.GetMessageId())
	assert.Equal(t, key, rewind.GetAgainMessageId())
	rewound = call(func() error {
		_, err := rewinder.Rewind(t.Context(), "c2", hubloov1.RewindMode_REWIND_MODE_CODE)
		return err
	})
	rewind = h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Rewound{}}).GetRewind()
	require.NoError(t, <-rewound)
	assert.Equal(t, "c2", rewind.GetMessageId())
	assert.Empty(t, rewind.GetAgainMessageId(), "a message given once has but the one of the app")
}

func TestAMessageTheResumedAgentLetGoRunsOnceGivenAgain(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), duplicate, "And now?", nil, false))
	fixture(t, h, "resumed_duplicate.jsonl")
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_MessageDropped{MessageDropped: &runnerv1.MessageDropped{
		MessageId: duplicate,
	}}}

	updates := until[executor.Untaken](t, h)

	assert.Empty(t, ofType[executor.TurnEnded](updates), "the turn of the agent was not the turn of the message")
	assert.Empty(t, ofType[executor.Taken](updates))
	untaken := ofType[executor.Untaken](updates)[0]
	assert.Equal(t, duplicate, untaken.ClientMessageID)

	// The service gives it again, and the agent takes it under its new identifier.
	require.NoError(t, h.run.SendAgain(t.Context(), untaken.ClientMessageID, untaken.Text, nil))
	commands := h.process.sent()
	key := commands[len(commands)-1].GetSend().GetId()
	require.NotEqual(t, duplicate, key)
	h.process.events <- agentMessage(`{"type":"command_lifecycle","command_uuid":"` + key + `","state":"started"}`)
	h.process.events <- agentMessage(`{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Now."}]},` +
		`"user_message_uuid":"` + key + `"}`)
	h.process.events <- agentMessage(`{"type":"result","subtype":"success","num_turns":1,"usage":{"input_tokens":50},` +
		`"user_message_uuids":["` + key + `"],"origin":{"kind":"human"}}`)

	ran := until[executor.TurnEnded](t, h)
	require.Len(t, ofType[executor.Taken](ran), 1, "the message given again is taken")
}

// ofType returns the updates of type T, in order.
func ofType[T executor.Update](updates []executor.Update) []T {
	var out []T
	for _, u := range updates {
		if v, ok := u.(T); ok {
			out = append(out, v)
		}
	}
	return out
}
