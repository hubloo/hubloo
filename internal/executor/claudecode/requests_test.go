package claudecode_test

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/executor/executortest"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

func TestTheRunPassesTheContractOfTheCapabilities(t *testing.T) {
	executortest.Run(t, func(t *testing.T) executor.Run {
		t.Helper()
		return startRun(t).run
	})
}

// requestOf returns the request id a command carries, empty for a command that carries none.
func requestOf(command *runnerv1.Command) string {
	switch c := command.GetCommand().(type) {
	case *runnerv1.Command_ListModels:
		return c.ListModels.GetRequestId()
	case *runnerv1.Command_ListCommands:
		return c.ListCommands.GetRequestId()
	case *runnerv1.Command_Rewind:
		return c.Rewind.GetRequestId()
	case *runnerv1.Command_Fork:
		return c.Fork.GetRequestId()
	case *runnerv1.Command_Withdraw:
		return c.Withdraw.GetRequestId()
	default:
		return ""
	}
}

// replyTo waits for the next request the run sends, and has the runner answer it with reply,
// whose request id it fills; it returns the command of the request.
func (h *harness) replyTo(t *testing.T, reply *runnerv1.Reply) *runnerv1.Command {
	t.Helper()
	command := h.awaitRequest(t)
	reply.RequestId = requestOf(command)
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Reply{Reply: reply}}
	return command
}

// awaitRequest waits for the next request of the run the test has not awaited yet, and returns its
// command. It counts the requests from the start of the run, not from its own call: the request
// may well be sent before the test gets here.
func (h *harness) awaitRequest(t *testing.T) *runnerv1.Command {
	t.Helper()
	h.requests++
	var found *runnerv1.Command
	require.Eventually(t, func() bool {
		n := 0
		for _, command := range h.process.sent() {
			if requestOf(command) != "" {
				n++
				if n == h.requests {
					found = command
					return true
				}
			}
		}
		return false
	}, testTimeout, time.Millisecond)
	return found
}

// call runs f away from the test, which plays the runner meanwhile, and returns its error.
func call(f func() error) <-chan error {
	done := make(chan error, 1)
	go func() { done <- f() }()
	return done
}

func TestModelsComeInTheOrderOfTheMenu(t *testing.T) {
	h := startRun(t)
	lister, ok := h.run.(executor.ModelLister)
	require.True(t, ok)
	var models []*hubloov1.Model
	done := call(func() error {
		got, err := lister.Models(t.Context())
		models = got.GetModels()
		return err
	})

	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Models{Models: &runnerv1.ModelList{
		Models: []*runnerv1.ModelInfo{
			{Value: "claude-haiku-5-5", DisplayName: "Haiku 5.5", Description: "Fast"},
			{Value: "sonnet", ResolvedModel: "claude-sonnet-5", DisplayName: "Sonnet"},
			{Value: "opus", ResolvedModel: "claude-opus-5-5", DisplayName: "Opus", EffortLevels: []string{"high", "max"}},
		},
	}}})

	require.NoError(t, <-done)
	require.Len(t, models, 3)
	assert.Equal(t, &hubloov1.Model{
		Id: "opus", ResolvedId: "claude-opus-5-5", DisplayName: "Opus", Provider: "anthropic",
		Family: "opus", Version: "5.5", Order: 0, EffortLevels: []string{"high", "max"},
	}, models[0])
	assert.Equal(t, []string{"opus", "sonnet", "claude-haiku-5-5"},
		[]string{models[0].GetId(), models[1].GetId(), models[2].GetId()})
	assert.Equal(t, []int32{0, 1, 2}, []int32{models[0].GetOrder(), models[1].GetOrder(), models[2].GetOrder()})
}

func TestModelsTakeTheProviderOfTheEnvironment(t *testing.T) {
	h := startRunAs(t, executor.Spec{SessionID: "ses_1", Settings: &hubloov1.SessionSettings{
		Env: map[string]string{"CLAUDE_CODE_USE_VERTEX": "1"},
	}})
	lister, ok := h.run.(executor.ModelLister)
	require.True(t, ok)
	var models []*hubloov1.Model
	done := call(func() error {
		got, err := lister.Models(t.Context())
		models = got.GetModels()
		return err
	})

	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Models{Models: &runnerv1.ModelList{
		Models: []*runnerv1.ModelInfo{{Value: "claude-opus-5-5"}},
	}}})

	require.NoError(t, <-done)
	require.Len(t, models, 1)
	assert.Equal(t, "vertex", models[0].GetProvider())
}

// listModels asks the run for its models, the test answering as the runner with list.
func listModels(t *testing.T, h *harness, list *runnerv1.ModelList) *hubloov1.ListModelsResponse {
	t.Helper()
	lister, ok := h.run.(executor.ModelLister)
	require.True(t, ok)
	var got *hubloov1.ListModelsResponse
	done := call(func() (err error) { got, err = lister.Models(t.Context()); return err })
	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Models{Models: list}})
	require.NoError(t, <-done)
	return got
}

func TestTheDefaultIsTheModelAndTheEffortAnAgentGivenNoneRuns(t *testing.T) {
	h := startRun(t)

	got := listModels(t, h, &runnerv1.ModelList{
		Models: []*runnerv1.ModelInfo{
			{Value: "default", ResolvedModel: "claude-sonnet-5-5", DisplayName: "Default (recommended)"},
			{Value: "opus", ResolvedModel: "claude-opus-5-5", DisplayName: "Opus"},
		},
		AppliedModel: "claude-opus-5-5", AppliedEffort: "medium", ConfiguredModel: "opus[1m]",
	})

	assert.Len(t, got.GetModels(), 1, "the row of the default names no model")
	assert.Equal(t, "opus", got.GetModels()[0].GetId())
	assert.Equal(t, "claude-opus-5-5[1m]", got.GetDefaultModel(), "the settings of the machine name the window")
	assert.Equal(t, "medium", got.GetDefaultEffort())
	assert.Equal(t, "medium", got.GetRunningEffort())
}

func TestTheWindowOfTheSettingsGoesOnlyWithTheModelTheyName(t *testing.T) {
	h := startRun(t)
	rows := []*runnerv1.ModelInfo{
		{Value: "opus", ResolvedModel: "claude-opus-5-5"},
		{Value: "sonnet", ResolvedModel: "claude-sonnet-5-5"},
	}

	sonnet := listModels(t, h, &runnerv1.ModelList{
		Models: rows, AppliedModel: "claude-sonnet-5-5", ConfiguredModel: "opus[1m]",
	})
	full := listModels(t, h, &runnerv1.ModelList{
		Models: rows, AppliedModel: "claude-opus-5-5", ConfiguredModel: "claude-opus-5-5[1m]",
	})

	assert.Equal(t, "claude-sonnet-5-5", sonnet.GetDefaultModel(), "the environment of the session runs another model")
	assert.Equal(t, "claude-opus-5-5[1m]", full.GetDefaultModel())
}

func TestAnAgentThatDoesNotSayIsNeverGivenTheDefaultRow(t *testing.T) {
	h := startRun(t)

	got := listModels(t, h, &runnerv1.ModelList{Models: []*runnerv1.ModelInfo{
		{Value: "default", ResolvedModel: "claude-sonnet-5-5"},
	}})

	assert.Empty(t, got.GetModels())
	assert.Empty(t, got.GetDefaultModel(), "the default row resolves to the account, not to the settings")
	assert.Empty(t, got.GetDefaultEffort())
}

func TestAnAgentThatDoesNotSayTellsTheModelItDeclaredAsItsTurnStarted(t *testing.T) {
	h := startRun(t)
	h.process.events <- agentMessage(`{"type":"system","subtype":"init","session_id":"claude-1","model":"claude-opus-5-5"}`)
	h.next(t)

	got := listModels(t, h, &runnerv1.ModelList{})

	assert.Equal(t, "claude-opus-5-5", got.GetDefaultModel())
}

func TestAnAgentGivenAModelTellsOnlyTheEffortItRuns(t *testing.T) {
	h := startRunAs(t, executor.Spec{SessionID: "ses_1", Settings: &hubloov1.SessionSettings{Model: "haiku"}})
	applied := &runnerv1.ModelList{AppliedModel: "claude-haiku-5-5", AppliedEffort: "low"}

	got := listModels(t, h, applied)

	assert.Empty(t, got.GetDefaultModel())
	assert.Empty(t, got.GetDefaultEffort(), "the default effort goes with the default model")
	assert.Equal(t, "low", got.GetRunningEffort())
}

func TestAnAgentGivenAnEffortOrSwitchedToAModelTellsNoDefault(t *testing.T) {
	h := startRunAs(t, executor.Spec{SessionID: "ses_1", Settings: &hubloov1.SessionSettings{Effort: "low"}})
	applied := &runnerv1.ModelList{AppliedModel: "claude-opus-5-5", AppliedEffort: "low"}
	got := listModels(t, h, applied)
	assert.Equal(t, "claude-opus-5-5", got.GetDefaultModel())
	assert.Empty(t, got.GetDefaultEffort())
	assert.Empty(t, got.GetRunningEffort(), "the session names its effort")

	h = startRun(t)
	require.NoError(t, h.run.SetModel(t.Context(), "haiku"))
	got = listModels(t, h, applied)
	assert.Empty(t, got.GetDefaultModel(), "a model switched to is no default")
	assert.Empty(t, got.GetDefaultEffort())
	assert.Equal(t, "low", got.GetRunningEffort())
}

func TestTheDefaultModelWaitsForTheNextStart(t *testing.T) {
	h := startRunAs(t, executor.Spec{SessionID: "ses_1", Settings: &hubloov1.SessionSettings{Model: "sonnet"}})

	err := h.run.SetModel(t.Context(), "")

	require.ErrorIs(t, err, executor.ErrUnsupported, "the SDK would fall back to the default of the account")
	assert.Empty(t, h.process.sent(), "nothing reaches the runner")
	got := listModels(t, h, &runnerv1.ModelList{AppliedModel: "claude-sonnet-5-5", AppliedEffort: "medium"})
	assert.Empty(t, got.GetDefaultModel(), "the agent still runs the model it was given")
}

func TestCommandsLeaveOutThoseOfTheTerminalAndThoseOffTheApp(t *testing.T) {
	h := startRun(t)
	lister, ok := h.run.(executor.CommandLister)
	require.True(t, ok)
	var commands []*hubloov1.Command
	done := call(func() (err error) { commands, err = lister.Commands(t.Context()); return err })

	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Commands{Commands: &runnerv1.CommandList{
		Commands: []*runnerv1.SlashCommand{
			{Name: "pdf", Description: "Reads a PDF", ArgumentHint: "<file>", Skill: true},
			{Name: "usage", Description: "Shows the usage", Aliases: []string{"cost"}, Builtin: true},
			{Name: "exit", Builtin: true, TerminalOnly: true},
			{Name: "heapdump", Builtin: true},
			{Name: "__remote-workflow", Builtin: true},
		},
	}}})

	require.NoError(t, <-done)
	assert.Equal(t, []*hubloov1.Command{
		{Name: "pdf", Description: "Reads a PDF", ArgumentHint: "<file>", Kind: hubloov1.CommandKind_COMMAND_KIND_SKILL},
		{
			Name: "usage", Description: "Shows the usage", Aliases: []string{"cost"},
			Kind: hubloov1.CommandKind_COMMAND_KIND_COMMAND, Builtin: true,
		},
	}, commands)
}

func TestCommandsMayBeNone(t *testing.T) {
	h := startRun(t)
	lister, ok := h.run.(executor.CommandLister)
	require.True(t, ok)
	var commands []*hubloov1.Command
	done := call(func() (err error) { commands, err = lister.Commands(t.Context()); return err })

	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Commands{Commands: &runnerv1.CommandList{}}})

	require.NoError(t, <-done)
	assert.Empty(t, commands)
	assert.NotNil(t, commands)
}

func TestRewindAsksTheRunnerInItsMode(t *testing.T) {
	modes := map[hubloov1.RewindMode]runnerv1.RewindMode{
		hubloov1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE: runnerv1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE,
		hubloov1.RewindMode_REWIND_MODE_CONVERSATION:          runnerv1.RewindMode_REWIND_MODE_CONVERSATION,
		hubloov1.RewindMode_REWIND_MODE_CODE:                  runnerv1.RewindMode_REWIND_MODE_CODE,
	}
	for mode, want := range modes {
		h := startRun(t)
		rewinder, ok := h.run.(executor.Rewinder)
		require.True(t, ok)
		var result executor.RewindResult
		done := call(func() (err error) { result, err = rewinder.Rewind(t.Context(), "c2", mode); return err })

		command := h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Rewound{Rewound: &runnerv1.Rewound{
			FilesChanged: []string{"src/a.go"}, Insertions: 3, Deletions: 1, SkippedLinks: 2,
		}}})

		require.NoError(t, <-done)
		assert.Equal(t, "c2", command.GetRewind().GetMessageId())
		assert.Equal(t, want, command.GetRewind().GetMode())
		assert.Equal(t, executor.RewindResult{
			FilesChanged: []string{"src/a.go"}, Insertions: 3, Deletions: 1, SkippedLinks: 2,
		}, result)
	}
}

func TestARewindOfTheConversationSaysSoAfterTheTailOfTheTurn(t *testing.T) {
	h := startRun(t)
	rewinder, ok := h.run.(executor.Rewinder)
	require.True(t, ok)
	done := call(func() error {
		_, err := rewinder.Rewind(t.Context(), "c2", hubloov1.RewindMode_REWIND_MODE_CONVERSATION)
		return err
	})
	command := h.awaitRequest(t)

	// The runner writes what the interrupted turn still had before its reply.
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_PermissionRequest{PermissionRequest: &runnerv1.PermissionRequest{
		RequestId: "per_1", ToolName: "Bash",
	}}}
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Reply{Reply: &runnerv1.Reply{
		RequestId: requestOf(command), Result: &runnerv1.Reply_Rewound{Rewound: &runnerv1.Rewound{}},
	}}}

	require.NoError(t, <-done)
	_, pending := h.next(t).(executor.PermissionPending)
	assert.True(t, pending)
	var rewound executor.Update
	for rewound == nil {
		if u, ok := h.next(t).(executor.Rewound); ok {
			rewound = u
		}
	}
	assert.Equal(t, executor.Rewound{ClientMessageID: "c2"}, rewound)
}

func TestARewindOfTheConversationStopsTheBackgroundTasks(t *testing.T) {
	h := startRun(t)
	rewinder, ok := h.run.(executor.Rewinder)
	require.True(t, ok)
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_AgentMessage{AgentMessage: &runnerv1.AgentMessage{
		Json: `{"type":"system","subtype":"task_started","task_id":"bash_1","task_type":"local_bash","description":"Watch"}`,
	}}}
	done := call(func() error {
		_, err := rewinder.Rewind(t.Context(), "c2", hubloov1.RewindMode_REWIND_MODE_CONVERSATION)
		return err
	})
	command := h.awaitRequest(t)
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Reply{Reply: &runnerv1.Reply{
		RequestId: requestOf(command), Result: &runnerv1.Reply_Rewound{Rewound: &runnerv1.Rewound{}},
	}}}
	require.NoError(t, <-done)

	// The agent that takes over runs in a new process: the one before stopped its tasks.
	var tasks []executor.BackgroundTask
	for {
		u := h.next(t)
		if task, ok := u.(executor.BackgroundTask); ok {
			tasks = append(tasks, task)
		}
		if _, ok := u.(executor.Rewound); ok {
			break
		}
	}
	assert.Equal(t, []executor.BackgroundTask{
		{ID: "bash_1", Command: "Watch", Status: executor.BackgroundRunning},
		{ID: "bash_1", Command: "Watch", Status: executor.BackgroundStopped},
	}, tasks)
}

func TestARewindOfTheConversationDropsTheMessagesTheRunnerDropped(t *testing.T) {
	h := startRun(t)
	for _, id := range []string{"c1", "c2", "c3", "c4"} {
		require.NoError(t, h.run.Send(t.Context(), id, "text "+id, nil, false))
	}
	rewinder, ok := h.run.(executor.Rewinder)
	require.True(t, ok)
	done := call(func() error {
		_, err := rewinder.Rewind(t.Context(), "c1", hubloov1.RewindMode_REWIND_MODE_CONVERSATION)
		return err
	})

	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Rewound{Rewound: &runnerv1.Rewound{
		DroppedMessageIds: []string{"c2", "c3", "unknown"},
	}}})

	require.NoError(t, <-done)
	var rewound executor.Update
	for rewound == nil {
		if u, ok := h.next(t).(executor.Rewound); ok {
			rewound = u
		}
	}
	assert.Equal(t, executor.Rewound{ClientMessageID: "c1", Dropped: []string{"c2", "c3"}}, rewound)
	// A message dropped may be given again: it is sent to the runner anew.
	require.NoError(t, h.run.Send(t.Context(), "c2", "text c2", nil, false))
	sends := 0
	for _, command := range h.process.sent() {
		if command.GetSend().GetId() == "c2" {
			sends++
		}
	}
	assert.Equal(t, 2, sends)
}

func TestWithdrawTakesAMessageOutOfTheQueueOfTheAgent(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "first", nil, false))
	require.NoError(t, h.run.Send(t.Context(), "c2", "never mind", nil, false))
	withdrawer, ok := h.run.(executor.Withdrawer)
	require.True(t, ok)
	done := make(chan bool, 1)
	go func() {
		withdrawn, err := withdrawer.Withdraw(t.Context(), "c2")
		assert.NoError(t, err)
		done <- withdrawn
	}()

	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Withdrawn{Withdrawn: &runnerv1.Withdrawn{Withdrawn: true}}})

	assert.True(t, <-done)
	var withdrawn executor.Update
	for withdrawn == nil {
		if u, ok := h.next(t).(executor.Withdrawn); ok {
			withdrawn = u
		}
	}
	assert.Equal(t, executor.Withdrawn{ClientMessageID: "c2", ItemID: "itm_2"}, withdrawn)
	assert.Equal(t, "c2", h.process.sent()[len(h.process.sent())-1].GetWithdraw().GetMessageId())
	again, err := withdrawer.Withdraw(t.Context(), "c2")
	require.NoError(t, err)
	assert.True(t, again, "a repeat finds it withdrawn, without asking the runner")
	// A message withdrawn may be given again.
	require.NoError(t, h.run.Send(t.Context(), "c2", "never mind", nil, false))
}

func TestAMessageTheRunnerSaysWithdrawnLateIsFoundWithdrawn(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "first", nil, false))
	require.NoError(t, h.run.Send(t.Context(), "c2", "never mind", nil, false))
	withdrawer, ok := h.run.(executor.Withdrawer)
	require.True(t, ok)

	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_MessageDropped{
		MessageDropped: &runnerv1.MessageDropped{MessageId: "c2", Withdrawn: true},
	}}

	var withdrawn executor.Update
	for withdrawn == nil {
		if u, ok := h.next(t).(executor.Withdrawn); ok {
			withdrawn = u
		}
	}
	assert.Equal(t, executor.Withdrawn{ClientMessageID: "c2", ItemID: "itm_2"}, withdrawn)
	again, err := withdrawer.Withdraw(t.Context(), "c2")
	require.NoError(t, err)
	assert.True(t, again, "a repeat finds it withdrawn")
}

func TestWithdrawingAMessageTheAgentTookChangesNothing(t *testing.T) {
	h := startRun(t)
	require.NoError(t, h.run.Send(t.Context(), "c1", "first", nil, false))
	withdrawer, ok := h.run.(executor.Withdrawer)
	require.True(t, ok)
	nothing, err := withdrawer.Withdraw(t.Context(), "")
	require.NoError(t, err)
	assert.False(t, nothing, "a message without identifier is no message of the queue")
	done := make(chan bool, 1)
	go func() {
		withdrawn, err := withdrawer.Withdraw(t.Context(), "c1")
		assert.NoError(t, err)
		done <- withdrawn
	}()

	h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Withdrawn{Withdrawn: &runnerv1.Withdrawn{}}})

	assert.False(t, <-done)
	require.NoError(t, h.run.Send(t.Context(), "c1", "first", nil, false))
	sends := 0
	for _, command := range h.process.sent() {
		if command.GetSend().GetId() == "c1" {
			sends++
		}
	}
	assert.Equal(t, 1, sends, "the message stays given")
}

func TestARewindOfTheCodeOrARefusedOneLeavesTheConversation(t *testing.T) {
	for _, c := range []struct {
		mode  hubloov1.RewindMode
		reply *runnerv1.Reply
	}{
		{hubloov1.RewindMode_REWIND_MODE_CODE, &runnerv1.Reply{Result: &runnerv1.Reply_Rewound{Rewound: &runnerv1.Rewound{}}}},
		{hubloov1.RewindMode_REWIND_MODE_CONVERSATION, &runnerv1.Reply{Error: "resume refused"}},
	} {
		h := startRun(t)
		rewinder, ok := h.run.(executor.Rewinder)
		require.True(t, ok)
		done := call(func() error { _, err := rewinder.Rewind(t.Context(), "c2", c.mode); return err })

		h.replyTo(t, c.reply)
		err := <-done
		assert.Equal(t, c.reply.GetError() != "", err != nil)
		h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}}

		for {
			u := h.next(t)
			_, rewound := u.(executor.Rewound)
			require.False(t, rewound, c.mode.String())
			if _, exited := u.(executor.Exited); exited {
				break
			}
		}
	}
}

func TestForkReturnsTheNewSessionOfTheAgent(t *testing.T) {
	h := startRun(t)
	forker, ok := h.run.(executor.Forker)
	require.True(t, ok)
	var sessionID string
	done := call(func() (err error) { sessionID, err = forker.Fork(t.Context(), "c2"); return err })

	command := h.replyTo(t, &runnerv1.Reply{Result: &runnerv1.Reply_Forked{Forked: &runnerv1.Forked{SessionId: "fork-1"}}})

	require.NoError(t, <-done)
	assert.Equal(t, "c2", command.GetFork().GetMessageId())
	assert.Equal(t, "fork-1", sessionID)
}

func TestARefusedRewindSaysWhatChangedInTheFiles(t *testing.T) {
	h := startRun(t)
	rewinder, ok := h.run.(executor.Rewinder)
	require.True(t, ok)
	var result executor.RewindResult
	done := call(func() (err error) {
		result, err = rewinder.Rewind(t.Context(), "c2", hubloov1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE)
		return err
	})

	h.replyTo(t, &runnerv1.Reply{
		Error:  "the conversation goes on as it was: resume refused",
		Result: &runnerv1.Reply_Rewound{Rewound: &runnerv1.Rewound{FilesChanged: []string{"src/a.go"}, Insertions: 3}},
	})

	err := <-done
	require.ErrorIs(t, err, executor.ErrRefused)
	assert.Equal(t, executor.RewindResult{FilesChanged: []string{"src/a.go"}, Insertions: 3}, result)
}

func TestARequestTheRunnerRefusesSaysWhy(t *testing.T) {
	h := startRun(t)
	forker, ok := h.run.(executor.Forker)
	require.True(t, ok)
	done := call(func() error { _, err := forker.Fork(t.Context(), "c9"); return err })

	h.replyTo(t, &runnerv1.Reply{Error: "no message c9 of the user in the session"})

	err := <-done
	require.ErrorIs(t, err, executor.ErrRefused)
	assert.ErrorContains(t, err, "no message c9 of the user in the session")
}

func TestTheReasonOfARefusalKeepsNoQuoteNorPath(t *testing.T) {
	cases := map[string]string{
		"no message c9 of the user in the session":                           "no message c9 of the user in the session",
		"ENOENT: no such file, open '/Users/me/.claude/projects/-x/s.jsonl'": "ENOENT: no such file, open <path>",
		"the agent failed on \"my secret prompt\"\nat line 2":                "the agent failed on … at line 2",
		"run `rm -rf build` first":                                           "run … first",
		strings.Repeat("é", 400):                                             strings.Repeat("é", 300) + "…",
	}
	for said, kept := range cases {
		h := startRun(t)
		forker, ok := h.run.(executor.Forker)
		require.True(t, ok)
		done := call(func() error { _, err := forker.Fork(t.Context(), "c9"); return err })

		h.replyTo(t, &runnerv1.Reply{Error: said})

		err := <-done
		require.ErrorIs(t, err, executor.ErrRefused)
		assert.Equal(t, kept, executor.RefusalReason(err))
	}
}

func TestARequestEndsWhenTheRunnerExits(t *testing.T) {
	for _, exit := range []func(h *harness){
		func(h *harness) { h.process.close() },
		func(h *harness) {
			h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "done"}}}
		},
	} {
		h := startRun(t)
		lister, ok := h.run.(executor.ModelLister)
		require.True(t, ok)
		done := call(func() error { _, err := lister.Models(t.Context()); return err })
		h.awaitRequest(t)

		exit(h)

		require.ErrorIs(t, <-done, executor.ErrStopped)
		h.process.close()
	}
}

func TestARequestStopsWaitingWithItsContext(t *testing.T) {
	h := startRun(t)
	lister, ok := h.run.(executor.ModelLister)
	require.True(t, ok)
	ctx, cancel := context.WithCancel(t.Context())
	done := call(func() error { _, err := lister.Models(ctx); return err })
	command := h.awaitRequest(t)

	cancel()

	require.ErrorIs(t, <-done, context.Canceled)
	// The reply that comes too late is dropped, and the run goes on.
	h.process.events <- &runnerv1.Event{Event: &runnerv1.Event_Reply{Reply: &runnerv1.Reply{RequestId: requestOf(command)}}}
	assert.Empty(t, h.settle(t, "after"))
}

func TestARequestTheRunnerCannotTakeFails(t *testing.T) {
	h := startRun(t)
	h.process.sendErr = errors.New("broken pipe")
	lister, ok := h.run.(executor.CommandLister)
	require.True(t, ok)

	_, err := lister.Commands(t.Context())

	require.ErrorContains(t, err, "broken pipe")
}
