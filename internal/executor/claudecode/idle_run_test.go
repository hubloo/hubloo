package claudecode_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// compactions returns the messages of the service that had the agent compact its conversation.
func (h *harness) compactions() []*runnerv1.Send {
	var sends []*runnerv1.Send
	for _, command := range h.process.sent() {
		if send := command.GetSend(); send.GetText() == "/compact" {
			sends = append(sends, send)
		}
	}
	return sends
}

// answeredIdle has the agent of the run answer a message from a call whose context of 250,000
// tokens the cache keeps for an hour, with settings that allow an idle compaction.
func answeredIdle(t *testing.T, h *harness) {
	t.Helper()
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{}}}
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_IdleCompaction{IdleCompaction: &runnerv1.IdleCompaction{
		Allowed: true, MinTokens: 200_000,
	}}}
	require.NoError(t, h.run.Send(t.Context(), "c1", "hello", nil, false))
	h.process.events <- agentMessage(`{"type":"assistant","message":{"id":"msg_1","content":[{"type":"text","text":"Done."}],` +
		`"usage":{"input_tokens":2,"cache_read_input_tokens":240000,"cache_creation_input_tokens":10000,"output_tokens":20,` +
		`"cache_creation":{"ephemeral_1h_input_tokens":10000}}},"parent_tool_use_id":null,"uuid":"a1"}`)
	h.process.events <- agentMessage(`{"type":"result","subtype":"success","is_error":false,"duration_ms":1,` +
		`"usage":{},"user_message_uuids":["c1"]}`)
	h.settle(t, "answered")
}

func TestTheRunCompactsAnIdleAgentBeforeItsCacheExpires(t *testing.T) {
	h := startRun(t)
	answeredIdle(t, h)
	start := time.Unix(0, 0)

	h.ticks <- start.Add(53 * time.Minute)
	h.settle(t, "early")
	assert.Empty(t, h.compactions(), "the cache has six minutes and more to live")

	h.ticks <- start.Add(54 * time.Minute)
	require.Eventually(t, func() bool { return len(h.compactions()) == 1 }, testTimeout, time.Millisecond)
	h.ticks <- start.Add(55 * time.Minute)
	compaction := h.compactions()[0]
	key := compaction.GetId()
	assert.True(t, compaction.GetSynthetic(), "a message nobody typed")
	for _, line := range []string{
		`{"type":"command_lifecycle","command_uuid":"` + key + `","state":"started"}`,
		`{"type":"system","subtype":"status","status":"compacting"}`,
		`{"type":"system","subtype":"compact_boundary","compact_metadata":{"trigger":"manual","pre_tokens":250000}}`,
		`{"type":"result","subtype":"success","is_error":false,"usage":{},"origin":{"kind":"unclassified"},` +
			`"user_message_uuids":["` + key + `"]}`,
	} {
		h.process.events <- agentMessage(line)
	}
	updates := h.settle(t, "compacted")

	assert.Len(t, h.compactions(), 1, "once per call of the agent")
	assert.Empty(t, ofKind[executor.StateChanged](updates), "the session waits as it did")
	assert.Empty(t, ofKind[executor.TurnEnded](updates))
	var notices []*hubloov1.Notice
	for _, u := range ofKind[executor.ItemUpserted](updates) {
		if notice := u.Item.GetNotice(); notice != nil {
			notices = append(notices, notice)
		}
	}
	require.NotEmpty(t, notices)
	assert.True(t, notices[0].GetIdle())
	require.NoError(t, h.run.Stop(t.Context()))
}

func TestARunnerThatCannotTakeTheCompactionIsNotAskedAgain(t *testing.T) {
	h := startRun(t)
	answeredIdle(t, h)
	h.process.sendErr = assert.AnError

	h.ticks <- time.Unix(0, 0).Add(54 * time.Minute)
	h.ticks <- time.Unix(0, 0).Add(54*time.Minute + 10*time.Second)
	updates := h.settle(t, "refused")

	assert.Empty(t, ofKind[executor.StateChanged](updates))
	assert.Empty(t, ofKind[executor.Live](updates), "no turn opened")
}

func TestARewindOrAnotherModelLeavesNoCacheToKeepWarm(t *testing.T) {
	rewound := startRun(t)
	answeredIdle(t, rewound)
	rewinder, ok := rewound.run.(executor.Rewinder)
	require.True(t, ok)
	done := call(func() error {
		_, err := rewinder.Rewind(t.Context(), "c1", hubloov1.RewindMode_REWIND_MODE_CONVERSATION)
		return err
	})
	rewound.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Rewound{Rewound: &runnerv1.Rewound{}}})
	require.NoError(t, <-done)

	switched := startRun(t)
	answeredIdle(t, switched)
	require.NoError(t, switched.run.SetModel(t.Context(), "claude-sonnet-5-5"))

	for name, h := range map[string]*harness{"rewound": rewound, "switched": switched} {
		h.ticks <- time.Unix(0, 0).Add(54 * time.Minute)
		h.settle(t, name)
		assert.Empty(t, h.compactions(), name)
	}
}

func ofKind[T executor.Update](updates []executor.Update) []T {
	var out []T
	for _, u := range updates {
		if v, ok := u.(T); ok {
			out = append(out, v)
		}
	}
	return out
}
