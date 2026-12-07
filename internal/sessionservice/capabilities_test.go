package sessionservice_test

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

// userItem is the item the agent makes of a message of the user.
func userItem(executorID, clientMessageID, text string) *hubloov1.Item {
	return &hubloov1.Item{Id: executorID, Content: &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: clientMessageID, Text: text,
	}}}
}

func agentItem(executorID, text string) *hubloov1.Item {
	return &hubloov1.Item{Id: executorID, Content: &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: text}}}
}

// converse gives a session two exchanges, and waits until the last item is kept.
func converse(t *testing.T, e *env, run *fakeRun) {
	t.Helper()
	run.emit(
		executor.ItemUpserted{Item: userItem("u1", "msg_1", "hello")}, executor.ItemUpserted{Item: agentItem("a1", "hi")},
		executor.ItemUpserted{Item: userItem("u2", "msg_2", "more")}, executor.ItemUpserted{Item: agentItem("a2", "done")},
	)
	for range 4 {
		e.frame(t, isItem)
	}
}

func texts(items []*hubloov1.Item) []string {
	var out []string
	for _, it := range items {
		switch {
		case it.GetUserMessage() != nil:
			out = append(out, it.GetUserMessage().GetText())
		case it.GetAgentText() != nil:
			out = append(out, it.GetAgentText().GetText())
		default:
			out = append(out, "")
		}
	}
	return out
}

func TestTheMenusComeFromTheAgentOfTheSession(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)

	models, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	commands, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
	require.NoError(t, err)

	assert.Len(t, models.GetModels(), 2)
	assert.Equal(t, "review", commands.GetCommands()[0].GetName())
	_, err = e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: "ses_x"})
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestTheMenusOfAnAgentThatCannotListAreUnsupported(t *testing.T) {
	e := newEnv(t)
	e.exec.bare = true
	s, _ := e.create(t)

	_, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrUnsupported)
	_, err = e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrUnsupported)
	_, err = e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.ErrorIs(t, err, sessionservice.ErrUnsupported)
	_, err = e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.ErrorIs(t, err, sessionservice.ErrUnsupported)
}

func TestAnAgentThatFailsToListCannotAnswer(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.mu.Lock()
	run.capabilityErr = executor.ErrRefused
	run.mu.Unlock()

	_, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, executor.ErrRefused)
	run.mu.Lock()
	run.capabilityErr = errBoom
	run.mu.Unlock()
	_, err = e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrUnavailable)
	_, err = e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.ErrorIs(t, err, sessionservice.ErrUnavailable)
}

func TestFilesAreSuggestedInTheFolderTheAgentWorksIn(t *testing.T) {
	e := newEnv(t)
	// A search stops at the deadline of its context: a loaded machine gets a long one.
	ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
	defer cancel()
	folder, worktree := t.TempDir(), t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(folder, "main.go"), nil, 0o600))
	require.NoError(t, os.WriteFile(filepath.Join(worktree, "other.go"), nil, 0o600))
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: folder})
	require.NoError(t, err)
	e.exec.next(t)

	first, err := e.service.SuggestFiles(ctx, e.owner, &hubloov1.SuggestFilesRequest{SessionId: s.GetId(), Query: "ma"})
	require.NoError(t, err)
	e.tracker.send(project.Update{UserID: e.owner, SessionID: s.GetId(), Git: &hubloov1.GitState{SessionId: s.GetId(), Cwd: worktree}})
	moved, err := e.service.SuggestFiles(ctx, e.owner, &hubloov1.SuggestFilesRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	e.tracker.send(project.Update{UserID: e.owner, SessionID: s.GetId(), Git: &hubloov1.GitState{SessionId: s.GetId(), Cwd: "/nowhere"}})
	gone, err := e.service.SuggestFiles(ctx, e.owner, &hubloov1.SuggestFilesRequest{SessionId: s.GetId()})
	require.NoError(t, err)

	require.Len(t, first.GetFiles(), 1)
	assert.Equal(t, "main.go", first.GetFiles()[0].GetPath())
	require.Len(t, moved.GetFiles(), 1)
	assert.Equal(t, "other.go", moved.GetFiles()[0].GetPath())
	assert.Empty(t, gone.GetFiles())
	_, err = e.service.SuggestFiles(ctx, e.owner, &hubloov1.SuggestFilesRequest{SessionId: "ses_x"})
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestRewindWithdrawsTheMessagesItDrops(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	req := &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2", CommandId: "cmd_r"}

	resp, err := e.service.Rewind(t.Context(), e.owner, req)
	require.NoError(t, err)
	_, err = e.service.Rewind(t.Context(), e.owner, req)
	require.NoError(t, err)

	assert.Equal(t, []string{"main.go"}, resp.GetFilesChanged())
	assert.Equal(t, int32(3), resp.GetInsertions())
	assert.Equal(t, int32(1), resp.GetDeletions())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "", ""}, texts(items.GetItems()))
	run.mu.Lock()
	assert.Equal(t, []string{"msg_2/REWIND_MODE_CONVERSATION_AND_CODE"}, run.rewinds, "a repeat changes nothing")
	run.mu.Unlock()
}

func TestARewindDropsTheMessagesQueuedBeforeItAndKeepsThoseQueuedSince(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	before, since := queuedItem("q1", "msg_q1", "waiting"), queuedItem("q2", "msg_q2", "after")
	run.emit(executor.ItemUpserted{Item: before}, executor.ItemUpserted{Item: since})
	e.frame(t, isItem)
	e.frame(t, isItem)
	run.mu.Lock()
	run.rewindDropped = []string{"msg_q1"}
	run.mu.Unlock()

	resp, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", Mode: hubloov1.RewindMode_REWIND_MODE_CONVERSATION,
	})
	require.NoError(t, err)

	require.Len(t, resp.GetDropped(), 1)
	assert.Equal(t, "msg_q1", resp.GetDropped()[0].GetClientMessageId())
	assert.Equal(t, "waiting", resp.GetDropped()[0].GetText())
	assert.False(t, resp.GetDropped()[0].GetQueued())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "", "", "", "after"}, texts(items.GetItems()))
	assert.True(t, items.GetItems()[5].GetUserMessage().GetQueued(), "the message sent since waits for the next agent")
	// The message kept leaves the queue when the agent takes it, after the rewind.
	run.emit(executor.ItemUpserted{Item: userItem("q2", "msg_q2", "after")}, executor.ItemUpserted{Item: agentItem("a3", "later")})
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText().GetText() == "later" })
	items, err = e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	var shown []string
	for _, it := range items.GetItems() {
		if it.GetContent() != nil {
			shown = append(shown, texts([]*hubloov1.Item{it})...)
		}
	}
	assert.Equal(t, []string{"hello", "hi", "after", "later"}, shown)
}

func TestWithdrawTakesAMessageOutOfTheQueueAndItsItemOutOfTheConversation(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "msg_q1", "never mind")},
		executor.ItemUpserted{Item: queuedItem("q2", "msg_q2", "and this")})
	e.frame(t, isItem)
	e.frame(t, isItem)

	withdrawn, err := e.service.Withdraw(t.Context(), e.owner, &hubloov1.WithdrawMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_q1",
	})
	require.NoError(t, err)
	e.frame(t, func(f *hubloov1.ServerFrame) bool {
		return f.GetEvent().GetItem() != nil && f.GetEvent().GetItem().GetContent() == nil
	})

	assert.True(t, withdrawn)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "more", "done", "", "and this"}, texts(items.GetItems()))
	// A later update of the item withdrawn is ignored: the message never reaches the conversation.
	run.emit(executor.ItemUpserted{Item: userItem("q1", "msg_q1", "never mind")},
		executor.ItemUpserted{Item: agentItem("a3", "later")})
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText().GetText() == "later" })
	items, err = e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.NotContains(t, texts(items.GetItems()), "never mind")
}

func TestWithdrawingAMessageTheAgentTookOrWithoutAgentChangesNothing(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "msg_q1", "never mind")})
	e.frame(t, isItem)
	run.mu.Lock()
	run.taken = map[string]bool{"msg_q1": true}
	run.mu.Unlock()
	queued := &hubloov1.WithdrawMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_q1"}
	taken := &hubloov1.WithdrawMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"}

	withdrawn, err := e.service.Withdraw(t.Context(), e.owner, queued)
	require.NoError(t, err)
	assert.False(t, withdrawn, "the agent took it first")
	withdrawn, err = e.service.Withdraw(t.Context(), e.owner, taken)
	require.NoError(t, err)
	assert.False(t, withdrawn, "a message out of the queue is never asked for")
	run.mu.Lock()
	assert.Empty(t, run.withdrawals)
	run.capabilityErr = errors.New("the runner is gone")
	run.mu.Unlock()
	_, err = e.service.Withdraw(t.Context(), e.owner, queued)
	require.ErrorIs(t, err, sessionservice.ErrUnavailable)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	withdrawn, err = e.service.Withdraw(t.Context(), e.owner, taken)
	require.NoError(t, err)
	assert.False(t, withdrawn, "no agent runs, and the message waits in no queue")
	_, err = e.service.Withdraw(t.Context(), "someone else", taken)
	require.Error(t, err)
}

func TestSendNowHasTheAgentTakeAMessageWaitingInTheQueue(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "msg_q1", "and this")},
		executor.ItemUpserted{Item: queuedItem("q2", "msg_q2", "then that")})
	e.frame(t, isItem)
	e.frame(t, isItem)
	now := func(clientMessageID string) (bool, error) {
		return e.service.SendNow(t.Context(), e.owner, &hubloov1.SendMessageNowRequest{
			SessionId: s.GetId(), ClientMessageId: clientMessageID,
		})
	}

	sent, err := now("msg_q2")
	require.NoError(t, err)
	assert.True(t, sent)
	sent, err = now("msg_2")
	require.NoError(t, err)
	assert.False(t, sent, "a message out of the queue is never sent now")
	run.mu.Lock()
	assert.Equal(t, []string{"msg_q2"}, run.sentNow)
	assert.Zero(t, run.interrupts, "a send now is no stop")
	run.commandErr = errors.New("the runner is gone")
	run.mu.Unlock()
	_, err = now("msg_q1")
	require.ErrorIs(t, err, sessionservice.ErrUnavailable)
	run.mu.Lock()
	run.commandErr = executor.ErrStopped
	run.mu.Unlock()
	sent, err = now("msg_q1")
	require.NoError(t, err)
	assert.False(t, sent, "an agent that stopped took nothing")
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	sent, err = now("msg_q1")
	require.NoError(t, err)
	assert.False(t, sent, "no agent runs")
	_, err = e.service.SendNow(t.Context(), "someone else", &hubloov1.SendMessageNowRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_q1",
	})
	require.Error(t, err)
}

func TestSendNowStopsTheTurnOfAnAgentThatCannotMakeWay(t *testing.T) {
	e := newEnv(t)
	e.exec.bare = true
	s, run := e.create(t)
	converse(t, e, run)
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "msg_q1", "and this")})
	e.frame(t, isItem)

	sent, err := e.service.SendNow(t.Context(), e.owner, &hubloov1.SendMessageNowRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_q1",
	})

	require.NoError(t, err)
	assert.True(t, sent)
	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Empty(t, run.sentNow)
	assert.Equal(t, [][]string{{"msg_q1"}}, run.queuedAtStops, "the stop spares a turn that took it in")
}

func TestAStopNamesTheMessagesTheUserSawWaiting(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)

	require.NoError(t, e.service.Interrupt(t.Context(), e.owner, &hubloov1.InterruptSessionRequest{
		SessionId: s.GetId(), QueuedClientMessageIds: []string{"msg_q1", "msg_q2"},
	}))

	run.mu.Lock()
	defer run.mu.Unlock()
	assert.Equal(t, [][]string{{"msg_q1", "msg_q2"}}, run.queuedAtStops)
}

// manyItems returns n items of the agent of the session, every other one of a sub-agent, the last
// one's text last.
func manyItems(n int, last string) []executor.Update {
	updates := make([]executor.Update, 0, n)
	for i := range n {
		it := agentItem(fmt.Sprintf("many_%d", i), fmt.Sprintf("step %d", i))
		if i%2 == 0 {
			it.AgentId = "toolu_sub"
		}
		if i == n-1 {
			it.AgentId, it.GetAgentText().Text = "", last
		}
		updates = append(updates, executor.ItemUpserted{Item: it})
	}
	return updates
}

func TestWithdrawFindsItsMessageHoweverManyItemsCameSince(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "msg_q1", "never mind")})
	e.frame(t, isItem)
	run.emit(manyItems(240, "still at work")...)
	e.frame(t, func(f *hubloov1.ServerFrame) bool {
		return f.GetEvent().GetItem().GetAgentText().GetText() == "still at work"
	})

	withdrawn, err := e.service.Withdraw(t.Context(), e.owner, &hubloov1.WithdrawMessageRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_q1",
	})
	require.NoError(t, err)
	e.frame(t, func(f *hubloov1.ServerFrame) bool {
		return f.GetEvent().GetItem() != nil && f.GetEvent().GetItem().GetContent() == nil
	})

	assert.True(t, withdrawn)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId(), Limit: 500})
	require.NoError(t, err)
	assert.NotContains(t, texts(items.GetItems()), "never mind")
}

func TestWithdrawingWithoutAnAgentTakesTheMessageOutOfTheConversation(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.emit(executor.ItemUpserted{Item: queuedItem("q1", "msg_q1", "never mind")})
	e.frame(t, isItem)
	run.emit(manyItems(160, "still at work")...)
	e.frame(t, func(f *hubloov1.ServerFrame) bool {
		return f.GetEvent().GetItem().GetAgentText().GetText() == "still at work"
	})
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	req := &hubloov1.WithdrawMessageRequest{SessionId: s.GetId(), ClientMessageId: "msg_q1"}

	withdrawn, err := e.service.Withdraw(t.Context(), e.owner, req)
	require.NoError(t, err)
	again, err := e.service.Withdraw(t.Context(), e.owner, req)
	require.NoError(t, err)

	assert.True(t, withdrawn)
	assert.False(t, again, "it waits in the queue no more")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId(), Limit: 500})
	require.NoError(t, err)
	assert.NotContains(t, texts(items.GetItems()), "never mind")
}

func TestAMessageTheAgentLetGoIsGivenAgainOnce(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	preview := &hubloov1.ImagePreview{MediaType: "image/jpeg", Data: []byte("small"), Width: 800, Height: 600}
	queued := queuedItem("q1", "msg_q1", "and this")
	queued.GetUserMessage().Images = []*hubloov1.ImagePreview{preview}
	run.emit(executor.ItemUpserted{Item: queued})
	e.frame(t, isItem)
	given := len(run.messages())
	untaken := executor.Untaken{
		ClientMessageID: "msg_q1", ItemID: "q1", Text: "and this", Images: []*hubloov1.ImagePreview{preview},
	}

	run.emit(untaken)
	require.Eventually(t, func() bool { return len(run.messages()) == given+1 }, waitFor, time.Millisecond)
	// The item of the message given again, which the agent lets go too.
	untaken.ItemID = "q2"
	run.emit(executor.ItemUpserted{Item: queuedItem("q2", "msg_q1", "and this")}, untaken)
	e.frame(t, isItem)
	run.emit(executor.ItemUpserted{Item: agentItem("a3", "later")})
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText().GetText() == "later" })

	again := run.messages()[given:]
	require.Len(t, again, 1, "given again once")
	assert.Equal(t, "msg_q1", again[0].id)
	assert.True(t, again[0].again)
	assert.Equal(t, "and this", again[0].text)
	require.Len(t, again[0].images, 1)
	assert.True(t, proto.Equal(preview, again[0].images[0].Preview))
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	got := items.GetItems()
	require.Equal(t, []string{"hello", "hi", "more", "done", "", "", "and this", "later"}, texts(got),
		"both items let go are withdrawn, and the message stays as one the agent never got")
	kept := got[6].GetUserMessage()
	assert.Equal(t, "msg_q1", kept.GetClientMessageId())
	assert.False(t, kept.GetQueued())
	assert.False(t, kept.GetUnacknowledged())
	require.Len(t, kept.GetImages(), 1)
	assert.True(t, proto.Equal(preview, kept.GetImages()[0]))
}

func TestAMessageThatOpenedATurnTheAgentLetGoIsGivenAgain(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	opener := userItem("u3", "msg_3", "go on")
	opener.GetUserMessage().Unacknowledged = true
	run.emit(executor.ItemUpserted{Item: opener})
	e.frame(t, isItem)
	given := len(run.messages())

	run.emit(executor.Untaken{ClientMessageID: "msg_3", ItemID: "u3", Text: "go on"})
	require.Eventually(t, func() bool { return len(run.messages()) == given+1 }, waitFor, time.Millisecond)

	assert.Equal(t, "msg_3", run.messages()[given].id)
	assert.True(t, run.messages()[given].again, "under an identifier of its own, the agent may hold the first")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.NotContains(t, texts(items.GetItems()), "go on", "its item is withdrawn, the next one replaces it")
}

func queuedItem(id, clientMessageID, text string) *hubloov1.Item {
	it := userItem(id, clientMessageID, text)
	it.GetUserMessage().Queued = true
	return it
}

func TestRewindingTheCodeKeepsTheConversation(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)

	_, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", Mode: hubloov1.RewindMode_REWIND_MODE_CODE,
	})
	require.NoError(t, err)

	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "more", "done"}, texts(items.GetItems()))
	_, err = e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
}

func TestARefusedRewindKeepsTheConversationAndSaysWhatFilesCameBack(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	run.mu.Lock()
	run.capabilityErr = executor.ErrRefused
	run.mu.Unlock()

	resp, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})

	require.NoError(t, err)
	assert.True(t, resp.GetRefused())
	assert.Equal(t, []string{"main.go"}, resp.GetFilesChanged())
	assert.Equal(t, int32(3), resp.GetInsertions())
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "more", "done"}, texts(items.GetItems()))

	run.mu.Lock()
	run.rewindRestoresNothing = true
	run.mu.Unlock()
	_, err = e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.ErrorIs(t, err, executor.ErrRefused, "a refusal that brought nothing back is an error")
}

func TestARewindMidTurnWithdrawsTheTailOfTheTurnToo(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	// The turn the rewind interrupts still finishes its answer, and adds a line, before the agent
	// says the rewind is done.
	run.rewindTail = []*hubloov1.Item{agentItem("a2", "done, finished"), agentItem("a3", "one more")}

	_, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{
		SessionId: s.GetId(), ClientMessageId: "msg_2", Mode: hubloov1.RewindMode_REWIND_MODE_CONVERSATION,
	})
	require.NoError(t, err)

	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "", "", ""}, texts(items.GetItems()), "withdrawn when Rewind returns")

	// A late update of a withdrawn item is ignored; a new item after the rewind shows.
	run.emit(executor.ItemUpserted{Item: agentItem("a2", "back again")}, executor.ItemUpserted{Item: agentItem("a4", "new turn")})
	e.frame(t, func(f *hubloov1.ServerFrame) bool {
		return f.GetEvent().GetItem().GetAgentText().GetText() == "new turn"
	})
	items, err = e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi", "", "", "", "new turn"}, texts(items.GetItems()))
}

func TestRewindingAnArchivedSessionIsRefused(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))

	_, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})

	require.ErrorIs(t, err, sessionservice.ErrArchived)
	assert.Equal(t, 1, e.exec.count(), "no agent starts for it")
}

// stopped returns a session whose agent was stopped, then set to state, and the run it had.
func stopped(t *testing.T, e *env, state hubloov1.SessionState) *hubloov1.Session {
	t.Helper()
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"}, executor.StateChanged{State: waiting})
	e.session(t, s.GetId(), inState(waiting))
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	_, err := e.db.ExecContext(t.Context(), "UPDATE sessions SET state = ?, failure = ? WHERE id = ?", int32(state),
		mustFailure(t, state), s.GetId())
	require.NoError(t, err)
	return s
}

func mustFailure(t *testing.T, state hubloov1.SessionState) []byte {
	t.Helper()
	if state != failed {
		return nil
	}
	data, err := proto.Marshal(&hubloov1.SessionFailure{Kind: hubloov1.NoticeKind_NOTICE_KIND_FAILED, Code: "AGENT_FAILED"})
	require.NoError(t, err)
	return data
}

func TestTheMenusOfAnIdleSessionComeFromAnAgentStartedAsideThatChangesNothing(t *testing.T) {
	for _, state := range []hubloov1.SessionState{waiting, done, failed} {
		e := newEnv(t)
		s := stopped(t, e, state)
		before, err := e.service.Get(t.Context(), e.owner, s.GetId())
		require.NoError(t, err)

		models, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
		require.NoError(t, err)
		probe := e.exec.next(t)
		// The agent aside gave the commands with the models.
		commands, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
		require.NoError(t, err)

		assert.Len(t, models.GetModels(), 2, state.String())
		assert.Len(t, commands.GetCommands(), 1, state.String())
		spec := e.exec.spec(1)
		assert.Empty(t, spec.Resume, "the agent aside starts its own session")
		assert.Empty(t, spec.AgentSessionID)
		assert.True(t, spec.Aside, "the agent aside is told from the agent of the session")
		_, open := <-probe.updates
		for open {
			_, open = <-probe.updates
		}
		after, err := e.service.Get(t.Context(), e.owner, s.GetId())
		require.NoError(t, err)
		assert.Equal(t, before.GetState(), after.GetState(), state.String())
		assert.True(t, proto.Equal(before.GetFailure(), after.GetFailure()), state.String())
		// The next message starts the agent of the session, which no question started.
		require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
		e.exec.next(t)
		assert.Equal(t, "claude-1", e.exec.spec(2).Resume)
		assert.False(t, e.exec.spec(2).Aside)
	}
}

func TestTheMenusOfAnArchivedSessionAnswerButItsConversationIsRefused(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"})
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))

	models, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	e.exec.next(t)
	commands, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.NotEmpty(t, models.GetModels())
	assert.NotEmpty(t, commands.GetCommands())
	assert.Empty(t, e.exec.spec(1).Resume, "the agent aside never resumes the archived conversation")
	_, err = e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.ErrorIs(t, err, sessionservice.ErrArchived)
	assert.Equal(t, 2, e.exec.count(), "no agent starts for the fork")
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, got.GetArchived())
}

func TestAnAgentAsideThatCannotStartChangesNothing(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, done)
	e.exec.failStarts(errBoom)

	_, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})

	require.ErrorIs(t, err, sessionservice.ErrUnavailable)
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, done, got.GetState())
	assert.Nil(t, got.GetFailure())
}

func TestTheMenusOfAnAgentAsideWithoutThemAreUnsupported(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	e.exec.bare = true

	_, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})

	require.ErrorIs(t, err, sessionservice.ErrUnsupported)
}

func TestTheMenusOfIdleSessionsAreKeptForTheirFolderAndSettings(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	other := stopped(t, e, done)
	started := e.exec.count()

	commands, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	e.exec.next(t)
	models, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	for _, id := range []string{s.GetId(), other.GetId()} {
		keptCommands, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: id})
		require.NoError(t, err)
		keptModels, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: id})
		require.NoError(t, err)
		assert.True(t, proto.Equal(commands, keptCommands))
		assert.True(t, proto.Equal(models, keptModels))
	}

	assert.Equal(t, started+1, e.exec.count(), "one agent aside gives every menu, kept since")
}

func TestTheRequestsForTheMenusOfAnIdleSessionShareOneAgentAside(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	started := e.exec.count()
	gate := make(chan struct{})
	e.exec.menuGate = gate
	e.exec.described = make(chan struct{}, 8)

	var asking sync.WaitGroup
	models := make([]*hubloov1.ListModelsResponse, 2)
	commands := make([]*hubloov1.ListCommandsResponse, 2)
	for i := range 2 {
		asking.Go(func() {
			got, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
			assert.NoError(t, err)
			models[i] = got
		})
		asking.Go(func() {
			got, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
			assert.NoError(t, err)
			commands[i] = got
		})
	}
	probe := e.exec.next(t)
	// Every request has looked for the menus while the agent aside cannot answer yet.
	e.exec.describedTimes(t, 4)
	close(gate)
	asking.Wait()

	assert.Equal(t, started+1, e.exec.count(), "one agent aside answers every request")
	for i := range 2 {
		assert.Len(t, models[i].GetModels(), 2)
		assert.Len(t, commands[i].GetCommands(), 1)
	}
	probe.mu.Lock()
	defer probe.mu.Unlock()
	assert.Equal(t, 1, probe.stops)
}

// A request that found no menu kept, then asks for them once the refresh of another request has
// kept them, gets those rather than start an agent aside of its own.
func TestARequestForTheMenusAfterTheRefreshOfAnotherStartsNoAgent(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	started := e.exec.count()
	_, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	e.exec.next(t)

	require.NoError(t, sessionservice.RefreshMenusAfterAMiss(t.Context(), e.service, e.owner, s.GetId()))

	assert.Equal(t, started+1, e.exec.count(), "the menus kept answer the request that came late")
}

func TestARequestForTheMenusThatGoesAwayLeavesTheAgentAsideToTheOthers(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	started := e.exec.count()
	gate := make(chan struct{})
	e.exec.menuGate = gate
	e.exec.described = make(chan struct{}, 8)
	ctx, cancel := context.WithCancel(t.Context())

	gone := make(chan error, 1)
	go func() {
		_, err := e.service.ListModels(ctx, e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
		gone <- err
	}()
	e.exec.next(t)
	cancel()
	require.ErrorIs(t, <-gone, context.Canceled)
	waiting := make(chan error, 1)
	go func() {
		_, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
		waiting <- err
	}()
	e.exec.describedTimes(t, 2)
	close(gate)

	require.NoError(t, <-waiting)
	models, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Len(t, models.GetModels(), 2)
	assert.Equal(t, started+1, e.exec.count())
}

func TestAMenuTheAgentAsideFailsToGiveIsNotKept(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	started := e.exec.count()
	e.exec.bare = true

	_, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrUnsupported)
	e.exec.next(t)
	e.exec.bare = false
	_, err = e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	e.exec.next(t)

	assert.Equal(t, started+2, e.exec.count())
}

func TestTheMenusKeptAreThoseOfTheAgentTheExecutorWouldStart(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	e.exec.describeAs("claude 2.1.1", nil)
	list := func() {
		t.Helper()
		_, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
		require.NoError(t, err)
	}
	list()
	e.exec.next(t)
	started := e.exec.count()

	e.exec.describeAs("claude 2.1.2", nil)
	list()
	e.exec.next(t)
	list()
	assert.Equal(t, started+1, e.exec.count(), "another claude gives menus of its own")

	e.exec.describeAs("", errBoom)
	list()
	e.exec.next(t)
	list()
	e.exec.next(t)
	assert.Equal(t, started+3, e.exec.count(), "an agent that cannot be told keeps nothing")
}

// testClock is a clock the test moves, read by the service from any goroutine.
type testClock struct {
	mu  sync.Mutex
	now time.Time
}

func newTestClock(t *testing.T, e *env) *testClock {
	t.Helper()
	c := &testClock{now: time.Now()}
	sessionservice.SetClock(e.service, c.read)
	return c
}

func (c *testClock) read() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.now
}

func (c *testClock) advance(d time.Duration) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.now = c.now.Add(d)
}

// listCommand returns the name of the first slash command of a session, failing past waitFor: a
// menu kept answers at once.
func listCommand(t *testing.T, e *env, sessionID string) string {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	got, err := e.service.ListCommands(ctx, e.owner, &hubloov1.ListCommandsRequest{SessionId: sessionID})
	require.NoError(t, err)
	require.NotEmpty(t, got.GetCommands())
	return got.GetCommands()[0].GetName()
}

// nextMenus sets the slash command the next agents list, and holds their menus until gate closes.
func (e *env) nextMenus(command string, gate chan struct{}) {
	e.exec.mu.Lock()
	defer e.exec.mu.Unlock()
	e.exec.command, e.exec.menuGate = command, gate
}

func TestStaleMenusAnswerAtOnceWhileAnAgentAsideRefreshesThem(t *testing.T) {
	e := newEnv(t)
	clock := newTestClock(t, e)
	s := stopped(t, e, waiting)
	started := e.exec.count()
	assert.Equal(t, "review", listCommand(t, e, s.GetId()))
	e.exec.next(t)
	clock.advance(sessionservice.MenuStaleAfter - time.Second)
	assert.Equal(t, "review", listCommand(t, e, s.GetId()))
	assert.Equal(t, started+1, e.exec.count(), "a fresh menu starts no agent")

	gate := make(chan struct{})
	e.nextMenus("pdf", gate)
	clock.advance(time.Second)
	assert.Equal(t, "review", listCommand(t, e, s.GetId()), "the stale menu answers while the agent aside cannot")
	probe := e.exec.next(t)
	close(gate)

	require.Eventually(t, func() bool { return listCommand(t, e, s.GetId()) == "pdf" }, waitFor, 5*time.Millisecond)
	assert.Equal(t, started+2, e.exec.count())
	require.Eventually(t, func() bool {
		probe.mu.Lock()
		defer probe.mu.Unlock()
		return probe.stops == 1
	}, waitFor, 5*time.Millisecond, "the agent aside stops once it answered")
}

func TestTheRequestsForStaleMenusShareOneRefresh(t *testing.T) {
	e := newEnv(t)
	clock := newTestClock(t, e)
	s := stopped(t, e, waiting)
	started := e.exec.count()
	listCommand(t, e, s.GetId())
	e.exec.next(t)
	gate := make(chan struct{})
	e.nextMenus("pdf", gate)
	clock.advance(sessionservice.MenuStaleAfter)

	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	commands := make([]*hubloov1.ListCommandsResponse, 4)
	models := make([]*hubloov1.ListModelsResponse, 4)
	errs := make([]error, 8)
	var asking sync.WaitGroup
	for i := range 4 {
		asking.Go(func() {
			commands[i], errs[2*i] = e.service.ListCommands(ctx, e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
		})
		asking.Go(func() {
			models[i], errs[2*i+1] = e.service.ListModels(ctx, e.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
		})
	}
	asking.Wait()
	for i := range 4 {
		require.NoError(t, errs[2*i])
		require.NoError(t, errs[2*i+1])
		assert.Equal(t, "review", commands[i].GetCommands()[0].GetName(), "the stale menu answers every request")
		assert.Len(t, models[i].GetModels(), 2)
	}
	e.exec.next(t)
	close(gate)

	require.Eventually(t, func() bool { return listCommand(t, e, s.GetId()) == "pdf" }, waitFor, 5*time.Millisecond)
	assert.Equal(t, started+2, e.exec.count(), "one agent aside refreshes the menus for every request")
}

func TestTheMenusKeptAnswerAtOnceOnceTheServiceStartsAgain(t *testing.T) {
	e := newEnv(t)
	s := stopped(t, e, waiting)
	listCommand(t, e, s.GetId())
	e.exec.next(t)

	restarted := newEnvWith(t, e.db, fakeMachine{})

	assert.Equal(t, "review", listCommand(t, restarted, s.GetId()))
	models, err := restarted.service.ListModels(t.Context(), restarted.owner, &hubloov1.ListModelsRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Len(t, models.GetModels(), 2)
	assert.Zero(t, restarted.exec.count(), "the menus kept before the restart answer without an agent")
}

func TestTheMenusOfARunningAgentAnswerAtOnceAndFollowIt(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	started := e.exec.count()
	assert.Equal(t, "review", listCommand(t, e, s.GetId()))

	run.mu.Lock()
	run.command = "pdf"
	run.menuGate = make(chan struct{})
	gate := run.menuGate
	run.mu.Unlock()
	assert.Equal(t, "review", listCommand(t, e, s.GetId()), "the menu kept answers while the agent is asked again")
	close(gate)

	require.Eventually(t, func() bool { return listCommand(t, e, s.GetId()) == "pdf" }, waitFor, 5*time.Millisecond)
	assert.Equal(t, started, e.exec.count(), "the agent that runs answers, no agent starts aside")
}

func TestAFailedRefreshIsLoggedAndKeepsTheMenu(t *testing.T) {
	var logs syncBuffer
	e := newEnvLogged(t, sqlitetest.Open(t), fakeMachine{}, zerolog.New(&logs))
	clock := newTestClock(t, e)
	s := stopped(t, e, waiting)
	assert.Equal(t, "review", listCommand(t, e, s.GetId()))
	e.exec.next(t)
	e.exec.failStarts(errBoom)
	clock.advance(sessionservice.MenuStaleAfter)

	assert.Equal(t, "review", listCommand(t, e, s.GetId()))

	require.Eventually(t, func() bool { return strings.Contains(logs.String(), "refresh the menus") }, waitFor, 5*time.Millisecond)
	assert.Contains(t, logs.String(), `"level":"warn"`)
	assert.Equal(t, "review", listCommand(t, e, s.GetId()), "the menu kept stays after the refresh failed")
}

// stoppedIn returns an idle session whose settings differ by marker, so that its menus are kept
// apart from those of the others.
func stoppedIn(t *testing.T, e *env, marker string) *hubloov1.Session {
	t.Helper()
	s, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_" + marker,
		Settings: &hubloov1.SessionSettings{Env: map[string]string{"MARKER": marker}},
	})
	require.NoError(t, err)
	e.exec.next(t)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	return s
}

func TestAgentsAsideForTheMenusRunAtMostTwoAtOnce(t *testing.T) {
	e := newEnv(t)
	sessions := make([]*hubloov1.Session, 4)
	for i := range sessions {
		sessions[i] = stoppedIn(t, e, strconv.Itoa(i))
	}
	started := e.exec.count()
	gate := make(chan struct{})
	e.nextMenus("review", gate)

	var asking sync.WaitGroup
	errs := make([]error, len(sessions))
	for i, s := range sessions {
		asking.Go(func() {
			_, errs[i] = e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: s.GetId()})
		})
	}
	e.exec.next(t)
	e.exec.next(t)
	select {
	case <-e.exec.started:
		t.Fatal("a third agent started aside while two ran")
	case <-time.After(100 * time.Millisecond):
	}
	assert.Equal(t, started+sessionservice.MaxMenuProbes, e.exec.count())
	close(gate)
	e.exec.next(t)
	e.exec.next(t)
	asking.Wait()

	for i := range errs {
		require.NoError(t, errs[i])
	}
	assert.Equal(t, started+len(sessions), e.exec.count())
}

func TestARequestWaitingForAMenuNeverKeptPassesTheRefreshesInTheBackground(t *testing.T) {
	e := newEnv(t)
	clock := newTestClock(t, e)
	stale := []*hubloov1.Session{stoppedIn(t, e, "a"), stoppedIn(t, e, "b")}
	for _, s := range stale {
		listCommand(t, e, s.GetId())
		e.exec.next(t)
	}
	fresh := stoppedIn(t, e, "c")
	gate := make(chan struct{})
	e.nextMenus("review", gate)
	clock.advance(sessionservice.MenuStaleAfter)
	for _, s := range stale {
		listCommand(t, e, s.GetId())
	}
	e.exec.next(t)
	started := e.exec.count()

	waiting := make(chan error, 1)
	go func() {
		_, err := e.service.ListCommands(t.Context(), e.owner, &hubloov1.ListCommandsRequest{SessionId: fresh.GetId()})
		waiting <- err
	}()

	e.exec.next(t)
	assert.Equal(t, started+1, e.exec.count(), "the request that waits starts its agent while a refresh runs")
	close(gate)
	require.NoError(t, <-waiting)
}

func TestShutdownWaitsForTheRefreshesAndStartsNoMore(t *testing.T) {
	e := newEnv(t)
	clock := newTestClock(t, e)
	s := stopped(t, e, waiting)
	listCommand(t, e, s.GetId())
	e.exec.next(t)
	e.nextMenus("pdf", make(chan struct{}))
	clock.advance(sessionservice.MenuStaleAfter)
	listCommand(t, e, s.GetId())
	e.exec.next(t)
	started := e.exec.count()

	ctx, cancel := context.WithTimeout(t.Context(), waitFor)
	defer cancel()
	require.NoError(t, e.service.Shutdown(ctx), "the refresh held by its agent ends with the service")

	assert.Equal(t, "review", listCommand(t, e, s.GetId()), "the menu kept still answers")
	_, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: stoppedSession(t, e)})
	require.ErrorIs(t, err, sessionservice.ErrShuttingDown, "a menu never kept waits for no refresh")
	assert.Equal(t, started, e.exec.count(), "no agent starts aside once the service stops")
}

// stoppedSession returns the identifier of a session whose menus were never asked for, under
// other settings than the others.
func stoppedSession(t *testing.T, e *env) string {
	t.Helper()
	sess := &hubloov1.Session{Kind: sessionservice.DefaultKind, Cwd: work, Settings: &hubloov1.SessionSettings{Env: map[string]string{"MARKER": "never"}}}
	require.NoError(t, e.sessions.Create(t.Context(), e.owner, sess))
	return sess.GetId()
}

func TestForkingAnIdleSessionResumesItsConversationAside(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ExecutorSessionKnown{ExecutorSessionID: "claude-1"})
	converse(t, e, run)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))
	e.exec.forkID = "claude-fork"

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.NoError(t, err)

	e.exec.next(t)
	assert.Equal(t, "claude-1", e.exec.spec(1).Resume, "the agent aside resumes the conversation")
	resume, started, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, forked.GetSession().GetId())
	require.NoError(t, err)
	assert.Equal(t, "claude-fork", resume)
	assert.True(t, started)
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, waiting, got.GetState())
}

func TestForkingASessionWhoseAgentNeverStartedStartsAfresh(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: s.GetId()}))

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)

	assert.Equal(t, 1, e.exec.count(), "no agent starts to fork nothing")
	_, started, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, forked.GetSession().GetId())
	require.NoError(t, err)
	assert.False(t, started)
}

func TestAForkLeavesTheQueuedMessagesBehind(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.forkID = "claude-fork"
	queued := userItem("u9", "msg_9", "later")
	queued.GetUserMessage().Queued = true
	run.emit(executor.ItemUpserted{Item: userItem("u1", "msg_1", "hello")}, executor.ItemUpserted{Item: queued},
		executor.ItemUpserted{Item: userItem("u2", "msg_2", "more")})
	for range 3 {
		e.frame(t, isItem)
	}

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.NoError(t, err)

	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: forked.GetSession().GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello"}, texts(items.GetItems()))
}

func TestForkStartsANewSessionWithTheConversationBeforeTheMessage(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.forkID = "claude-fork"
	converse(t, e, run)
	req := &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2", CommandId: "cmd_f"}

	forked, err := e.service.Fork(t.Context(), e.owner, req)
	require.NoError(t, err)
	again, err := e.service.Fork(t.Context(), e.owner, req)
	require.NoError(t, err)

	fork := forked.GetSession()
	assert.NotEqual(t, s.GetId(), fork.GetId())
	assert.Equal(t, fork.GetId(), again.GetSession().GetId(), "a repeat answers the first fork")
	assert.Equal(t, work, fork.GetCwd())
	assert.Equal(t, s.GetId(), fork.GetForkedFromSessionId())
	assert.Equal(t, "hello", fork.GetTitle(), "named after the first message of its untitled source")
	assert.Empty(t, fork.GetParentSessionId(), "a fork is no sub-agent")
	assert.Equal(t, "opus", fork.GetSettings().GetModel())
	assert.Equal(t, waiting, fork.GetState())
	agentSession, started, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, fork.GetId())
	require.NoError(t, err)
	assert.Equal(t, "claude-fork", agentSession)
	assert.True(t, started, "the agent resumes the session it forked")
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: fork.GetId()})
	require.NoError(t, err)
	assert.Equal(t, []string{"hello", "hi"}, texts(items.GetItems()))
	stored, err := e.sessions.Get(t.Context(), e.owner, fork.GetId())
	require.NoError(t, err)
	assert.Equal(t, "sk-secret", stored.GetSettings().GetEnv()["ANTHROPIC_API_KEY"], "the fork keeps the settings")
}

func TestForkingBeforeTheFirstMessageStartsAfresh(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)

	assert.Empty(t, forked.GetSession().GetTitle(), "the fork keeps no message to be named after")
	claimed, started, err := e.sessions.ExecutorSessionID(t.Context(), e.owner, forked.GetSession().GetId())
	require.NoError(t, err)
	assert.NotEmpty(t, claimed)
	assert.False(t, started)
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: forked.GetSession().GetId()})
	require.NoError(t, err)
	assert.Empty(t, items.GetItems())
	_, err = e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId()})
	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	_, err = e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: "ses_x", ClientMessageId: "m"})
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestAnUntitledSessionIsNamedAfterItsFirstMessageOnceATurnEnds(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ItemUpserted{Item: userItem("u1", "msg_1", "\n  Fix   the login\nof the app")}, executor.TurnEnded{})
	named := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetTitle() != "" })
	assert.Equal(t, "Fix the login", named.GetTitle())

	require.NoError(t, e.updater.SetTitle(t.Context(), e.owner, s.GetId(), "Login"))
	run.emit(executor.ItemUpserted{Item: userItem("u2", "msg_2", "more")}, executor.TurnEnded{},
		executor.ItemUpserted{Item: agentItem("a2", "marker")})
	e.frame(t, func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetItem().GetAgentText().GetText() == "marker" })
	kept, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "Login", kept.GetTitle(), "the title of the agent stands")
}

func TestARewindBeforeTheFirstMessageTakesTheTitleAway(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	converse(t, e, run)
	require.NoError(t, e.updater.SetTitle(t.Context(), e.owner, s.GetId(), "Greetings"))

	_, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.NoError(t, err)
	kept, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "Greetings", kept.GetTitle(), "the first message stays")

	_, err = e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)
	cleared, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Empty(t, cleared.GetTitle())

	run.emit(executor.ItemUpserted{Item: userItem("u3", "msg_3", "Another start")}, executor.TurnEnded{})
	named := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetTitle() != "" })
	assert.Equal(t, "Another start", named.GetTitle())
}

func TestASessionRewoundAfterALongConversationIsNamedAfterItsNewFirstMessage(t *testing.T) {
	e := newEnv(t)
	s, run := e.create(t)
	run.emit(executor.ItemUpserted{Item: userItem("u1", "msg_1", "hello")})
	for i := range 30 {
		run.emit(executor.ItemUpserted{Item: agentItem(fmt.Sprintf("a%d", i), "step")})
	}
	for range 31 {
		e.frame(t, isItem)
	}
	require.NoError(t, e.updater.SetTitle(t.Context(), e.owner, s.GetId(), "Greetings"))
	_, err := e.service.Rewind(t.Context(), e.owner, &hubloov1.RewindSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_1"})
	require.NoError(t, err)

	run.emit(executor.ItemUpserted{Item: userItem("u2", "msg_2", "Start over")}, executor.TurnEnded{})

	named := e.session(t, s.GetId(), func(s *hubloov1.Session) bool { return s.GetTitle() != "" })
	assert.Equal(t, "Start over", named.GetTitle())
}
