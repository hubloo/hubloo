package claudecode_test

import (
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

func agentMessage(json string) *runnerv1.Event {
	return &runnerv1.Event{Event: &runnerv1.Event_AgentMessage{AgentMessage: &runnerv1.AgentMessage{Json: json}}}
}

const resultJSON = `{"type":"result","subtype":"success","duration_ms":1,"is_error":false,"usage":{}}`

// settle waits until the run has handled every event given so far, and returns the updates it
// produced meanwhile.
func (h *harness) settle(t *testing.T, name string) []executor.Update {
	t.Helper()
	h.process.events <- agentMessage(`{"type":"system","subtype":"init","session_id":"` + name + `"}`)
	var updates []executor.Update
	for {
		u := h.next(t)
		if known, ok := u.(executor.ExecutorSessionKnown); ok && known.ExecutorSessionID == name {
			return updates
		}
		updates = append(updates, u)
	}
}

func TestUpdatesLeaveInTheOrderTheyHappen(t *testing.T) {
	for i := range 50 {
		h := startRun(t)
		require.NoError(t, h.run.Send(t.Context(), "c1", "first", nil, false))
		var wg sync.WaitGroup
		wg.Go(func() { h.process.events <- agentMessage(resultJSON) })
		wg.Go(func() { assert.NoError(t, h.run.Send(t.Context(), "c2", "second", nil, false)) })
		wg.Wait()

		turnEndedAt, secondAt := -1, -1
		queued := false
		var last hubloov1.SessionState
		for n, u := range h.settle(t, fmt.Sprintf("sentinel-%d", i)) {
			switch u := u.(type) {
			case executor.TurnEnded:
				turnEndedAt = n
			case executor.StateChanged:
				last = u.State
			case executor.ItemUpserted:
				if u.Item.GetUserMessage().GetClientMessageId() == "c2" && secondAt < 0 {
					secondAt, queued = n, u.Item.GetUserMessage().GetQueued()
				}
			}
		}
		require.GreaterOrEqual(t, turnEndedAt, 0)
		if secondAt > turnEndedAt {
			assert.Equal(t, hubloov1.SessionState_SESSION_STATE_WORKING, last, "sent after the turn ended")
			assert.False(t, queued)
		} else {
			assert.True(t, queued, "an item before the end of the turn waits in the queue")
			assert.Equal(t, hubloov1.SessionState_SESSION_STATE_WAITING, last, "queued before the turn ended")
		}
		require.NoError(t, h.run.Stop(t.Context()))
	}
}

func TestTheRunnerGoneWhileWorkingEndsWithOneExited(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "hello", nil, false))
	h.settle(t, "working")

	h.process.close()

	live, ok := h.next(t).(executor.Live)
	require.True(t, ok)
	assert.Equal(t, hubloov1.ActivityPhase_ACTIVITY_PHASE_IDLE, live.Event.GetActivity().GetPhase())
	assert.Equal(t, executor.Exited{Reason: executor.ExitLost, Error: "the runner exited with status 0 without saying why"}, h.next(t))
	h.closed(t)
}

func TestAStoppedRunnerGoneWhileWorkingWasStopped(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "hello", nil, false))
	h.settle(t, "working")

	require.NoError(t, h.run.Stop(t.Context()))

	h.next(t)
	assert.Equal(t, executor.Exited{Reason: executor.ExitStopped}, h.next(t))
	h.closed(t)
}

func TestARunnerDoneAfterStopWasStopped(t *testing.T) {
	h := startRun(t)
	h.process.closeOnStop = false

	stopped := make(chan error, 1)
	go func() { stopped <- h.run.Stop(t.Context()) }()
	require.Eventually(t, func() bool {
		h.process.mu.Lock()
		defer h.process.mu.Unlock()
		return h.process.stops > 0
	}, 5*time.Second, time.Millisecond)
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}}

	assert.Equal(t, executor.Exited{Reason: executor.ExitStopped}, h.next(t))
	h.closed(t)
	require.NoError(t, <-stopped)
	h.process.close()
}

func TestAMessageWithoutIdentifierLeavesTheQueueWhenTaken(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "first", nil, false))
	require.NoError(t, h.run.Send(t.Context(), "", "second", nil, false))
	require.NoError(t, h.run.Send(t.Context(), "", "third", nil, false))
	commands := h.process.sent()
	require.Len(t, commands, 3)
	key := commands[1].GetSend().GetId()
	assert.Regexp(t, `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`, key)
	assert.NotEqual(t, key, commands[2].GetSend().GetId())
	h.settle(t, "queued")

	h.process.events <- agentMessage(`{"type":"assistant","message":{"id":"m","content":[]},"user_message_uuid":"` + key + `"}`)

	taken := h.settle(t, "taken")
	require.Len(t, taken, 1)
	up, ok := taken[0].(executor.ItemUpserted)
	require.True(t, ok)
	assert.Equal(t, "second", up.Item.GetUserMessage().GetText())
	assert.Empty(t, up.Item.GetUserMessage().GetClientMessageId())
	assert.False(t, up.Item.GetUserMessage().GetQueued())
}

func TestContinueGivesTheAgentARequestOfTheServiceToGoOn(t *testing.T) {
	h := startRun(t)
	continuer, ok := h.run.(executor.Continuer)
	require.True(t, ok)

	require.NoError(t, continuer.Continue(t.Context()))

	commands := h.process.sent()
	require.Len(t, commands, 1)
	send := commands[0].GetSend()
	assert.True(t, send.GetSynthetic())
	assert.Contains(t, send.GetText(), "continue from where you left off")
	assert.Regexp(t, `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`, send.GetId())
	updates := h.settle(t, "continued")
	assert.Equal(t, []executor.Update{executor.StateChanged{State: hubloov1.SessionState_SESSION_STATE_WORKING}},
		filterStates(updates))
	for _, u := range updates {
		_, upserted := u.(executor.ItemUpserted)
		assert.False(t, upserted, "the conversation shows no message of the user for it")
	}
}

func TestContinueFailsOnceTheAgentExited(t *testing.T) {
	h := startRun(t)
	h.process.close()
	for {
		if _, ok := h.next(t).(executor.Exited); ok {
			break
		}
	}
	continuer, ok := h.run.(executor.Continuer)
	require.True(t, ok)

	require.ErrorIs(t, continuer.Continue(t.Context()), executor.ErrStopped)
}

// filterStates returns the changes of state among updates.
func filterStates(updates []executor.Update) []executor.Update {
	var out []executor.Update
	for _, u := range updates {
		if _, ok := u.(executor.StateChanged); ok {
			out = append(out, u)
		}
	}
	return out
}
