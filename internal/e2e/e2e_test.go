// Package e2e_test runs the service end to end: the real modules, database and Unix socket, with
// a fake runner in place of the agent, driven through the API and the stream as the app drives it.
package e2e_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/database/sqlite"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	keystorefile "github.com/hubloo/hubloo/internal/keystore/file"
	hubloostream "github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
)

// The secrets of the settings of the session: they reach the runner, or stay in the service, and
// never leave it through the API or the stream.
const (
	envSecret        = "sk-e2e-env-secret-0123456789"
	credentialSecret = "ghp_e2e-credential-secret-0123456789"
	settingsSecret   = "e2e-claude-settings-secret-0123456789"
)

// What the fake runner says, in testdata/fakerunner.
const (
	title    = "Fake agent session"
	streamed = "Hello from the fake agent."
)

// untilTurnEnds returns the frames up to the session waiting for the user once a turn has ended.
func untilTurnEnds(s *stream) []*hubloov1.ServerFrame {
	ended := false
	return s.until(func(frame *hubloov1.ServerFrame) bool {
		if frame.GetEvent().GetItem().GetTurnEnded() != nil {
			ended = true
		}
		sess := frame.GetEvent().GetSession()
		return ended && sess.GetState() == hubloov1.SessionState_SESSION_STATE_WAITING && len(sess.GetPendingPermissions()) == 0
	})
}

// requireConsecutive checks that the events are numbered from first on, without gap or duplicate.
func requireConsecutive(t *testing.T, evs []*hubloov1.Event, first int64) {
	t.Helper()
	for i, event := range evs {
		require.Equal(t, first+int64(i), event.GetSeq(), "event %d of %d", i, len(evs))
	}
}

// starts returns the Start commands the fake runner received, in order.
func starts(t *testing.T, cwd string) []*runnerv1.Start {
	t.Helper()
	var out []*runnerv1.Start
	for n := 1; ; n++ {
		data, err := os.ReadFile(filepath.Join(cwd, "start-"+strconv.Itoa(n)+".json"))
		if os.IsNotExist(err) {
			return out
		}
		require.NoError(t, err)
		start := &runnerv1.Start{}
		require.NoError(t, protojson.Unmarshal(data, start))
		out = append(out, start)
	}
}

func TestServiceRunsASessionEndToEnd(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()

	// 1. The machine.
	var machine hubloov1.GetMachineResponse
	h.call(http.MethodGet, "/v1/machine", nil, &machine)
	assert.Contains(t, machine.GetMachine().GetId(), "mch_")
	assert.Equal(t, runtime.GOOS, machine.GetMachine().GetOs())
	assert.Contains(t, machine.GetMachine().GetApiVersions(), "v1")

	// 2. The stream, from the first event.
	live, hello := h.dial()
	assert.Equal(t, machine.GetMachine().GetId(), hello.GetMachine().GetId())
	assert.Zero(t, hello.GetCursor())
	assert.Empty(t, events(live.subscribe(0)))

	// 3. A session, with secrets in its settings.
	settings := &hubloov1.SessionSettings{
		Model:              "claude-opus-e2e",
		PermissionMode:     "default",
		Env:                map[string]string{"ANTHROPIC_API_KEY": envSecret},
		Credentials:        map[string]string{"github": credentialSecret},
		ClaudeSettingsJson: `{"env":{"E2E_SETTING":"` + settingsSecret + `"}}`,
	}
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Settings: settings, Text: "List the files", ClientMessageId: "11111111-1111-4111-8111-111111111111",
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()
	require.NotEmpty(t, sessionID)
	assert.Equal(t, map[string]string{"ANTHROPIC_API_KEY": ""}, created.GetSession().GetSettings().GetEnv())
	assert.Equal(t, map[string]string{"github": ""}, created.GetSession().GetSettings().GetCredentials())
	assert.Empty(t, created.GetSession().GetSettings().GetClaudeSettingsJson())

	// The commands of the app apply once: given again, they change nothing and answer the same.
	var again hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &again)
	assert.Equal(t, sessionID, again.GetSession().GetId())

	// 4. The first turn: the message, the text streamed then complete, the title, and a question.
	first := live.until(isSession(func(s *hubloov1.Session) bool {
		return len(s.GetPendingPermissions()) > 0 && s.GetState() == hubloov1.SessionState_SESSION_STATE_WAITING
	}))
	requireInOrder(t, first,
		"session STARTING",
		`item user_message "List the files"`,
		"session WORKING",
		`item agent_text ""`,
		`delta @0 "Hello"`,
		`delta @5 " from"`,
		`delta @10 " the fake agent."`,
		`item agent_text "Hello from the fake agent."`,
		"item tool_call Bash RUNNING",
		`session WAITING title="Fake agent session" pending=per_1`,
	)
	// The tools of hubloo run beside the agent: the session is named before the agent goes on, but
	// maybe before the service has kept what the agent wrote earlier.
	titled, called := -1, -1
	for i, line := range describeAll(first) {
		if titled < 0 && strings.HasPrefix(line, "session ") && strings.Contains(line, `title="Fake agent session"`) {
			titled = i
		}
		if called < 0 && strings.HasPrefix(line, "item tool_call Bash") {
			called = i
		}
	}
	assert.Less(t, titled, called, "the session is named before the agent runs Bash")
	assert.GreaterOrEqual(t, titled, 0)
	assert.Equal(t, int64(1), events(first)[0].GetSeq())
	assert.Equal(t, sessionID, events(first)[0].GetSession().GetId())
	var textItem string
	for _, frame := range first {
		if text := frame.GetEvent().GetItem().GetAgentText(); text != nil {
			textItem = frame.GetEvent().GetItem().GetId()
		}
		if delta := frame.GetLive().GetTextDelta(); delta != nil {
			assert.Equal(t, textItem, delta.GetItemId(), "a delta names the item it appends to")
			assert.Equal(t, sessionID, frame.GetLive().GetSessionId())
		}
	}

	// 5. The answer to the question ends the turn.
	answer := &hubloov1.AnswerPermissionRequest{Allow: true, CommandId: "cmd_answer"}
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/permissions/per_1", answer, nil)
	answered := untilTurnEnds(live)
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/permissions/per_1", answer, nil)
	requireInOrder(t, answered,
		`session WORKING title="Fake agent session"`,
		"item tool_call Bash SUCCEEDED",
		"item turn_ended",
		`session WAITING title="Fake agent session"`,
	)

	// 6. A second message, a second turn.
	send := &hubloov1.SendMessageRequest{ClientMessageId: "22222222-2222-4222-8222-222222222222", Text: "Thanks"}
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages", send, nil)
	second := untilTurnEnds(live)
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages", send, nil)
	requireInOrder(t, second,
		`item user_message "Thanks"`,
		`session WORKING title="Fake agent session"`,
		`item agent_text "Answer 2."`,
		"item turn_ended",
		`session WAITING title="Fake agent session"`,
	)
	journaled := events(append(append(append([]*hubloov1.ServerFrame{}, first...), answered...), second...))
	requireConsecutive(t, journaled, 1)
	for _, line := range describeAll(append(append(first, answered...), second...)) {
		assert.NotContains(t, line, "FAILED")
		assert.NotContains(t, line, "INTERRUPTED")
	}

	// 7. The session as the API answers it.
	var got hubloov1.GetSessionResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID, nil, &got)
	assert.Equal(t, title, got.GetSession().GetTitle())
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_WAITING, got.GetSession().GetState())
	assert.True(t, got.GetSession().GetUnread())
	var listed hubloov1.ListSessionsResponse
	h.call(http.MethodGet, "/v1/sessions", nil, &listed)
	require.Len(t, listed.GetSessions(), 1)
	assert.Equal(t, sessionID, listed.GetSessions()[0].GetId())
	cursor := journaled[len(journaled)-1].GetSeq()
	assert.GreaterOrEqual(t, listed.GetCursor(), cursor, "the modules may have journaled more since")
	var items hubloov1.ListItemsResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, &items)
	var kinds []string
	for _, it := range items.GetItems() {
		kinds = append(kinds, describe(&hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{
			Event: &hubloov1.Event{Change: &hubloov1.Event_Item{Item: it}},
		}}))
	}
	assert.Equal(t, []string{
		`item user_message "List the files"`,
		`item agent_text "Hello from the fake agent."`,
		"item tool_call Bash SUCCEEDED",
		"item turn_ended",
		`item user_message "Thanks"`,
		`item agent_text "Answer 2."`,
		"item turn_ended",
	}, kinds)
	var asJSON struct {
		Session struct {
			Settings map[string]json.RawMessage `json:"settings"`
		} `json:"session"`
	}
	require.NoError(t, json.Unmarshal(h.getJSON("/v1/sessions/"+sessionID), &asJSON))
	assert.JSONEq(t, `{"ANTHROPIC_API_KEY":""}`, string(asJSON.Session.Settings["env"]))
	h.getJSON("/v1/sessions?include_archived=true")

	// What reached the runner: the variables, never the credentials nor the settings of the app.
	ran := starts(t, cwd)
	require.Len(t, ran, 1)
	assert.Equal(t, envSecret, ran[0].GetEnv()["ANTHROPIC_API_KEY"])
	assert.Equal(t, "claude-opus-e2e", ran[0].GetModel())
	assert.JSONEq(t, settings.GetClaudeSettingsJson(), ran[0].GetClaudeSettingsJson())
	assert.Empty(t, ran[0].GetResume())
	// The service claims the identifier of the session of the agent before the agent starts.
	agentSessionID := ran[0].GetSessionId()
	assert.Regexp(t, `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`, agentSessionID)
	data, err := os.ReadFile(filepath.Join(cwd, "start-1.json"))
	require.NoError(t, err)
	assert.NotContains(t, string(data), credentialSecret, "the credentials stay in the service")
	var tools []string
	for _, tool := range ran[0].GetTools() {
		tools = append(tools, tool.GetName())
	}
	assert.Contains(t, tools, "set_title")

	// The fake agent keeps no conversation: one stands where Claude Code would keep it, for the
	// agent to resume.
	kept := filepath.Join(h.cfg.ClaudeProjectsDir, "-work")
	require.NoError(t, os.MkdirAll(kept, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(kept, agentSessionID+".jsonl"), nil, 0o600))

	// 8. The service restarts on the same data: the session is there, and the stream resumes.
	h.stop()
	live.closed()
	h.start()
	h.call(http.MethodGet, "/v1/sessions/"+sessionID, nil, &got)
	assert.Equal(t, title, got.GetSession().GetTitle())
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_WAITING, got.GetSession().GetState())
	// The modules journal again in the background once the service restarts: subscribed once, a
	// stream gets each of their events once, whether replayed or live.
	resumed, hello := h.dial()
	assert.GreaterOrEqual(t, hello.GetCursor(), cursor)
	caughtUp := resumed.subscribe(cursor)
	assert.Empty(t, describeAll(caughtUp), "nothing happened to the session since the cursor")
	replay, _ := h.dial()
	replayed := conversation(events(replay.subscribe(0)))
	sent := conversation(journaled)
	require.Len(t, replayed, len(sent))
	for i := range replayed {
		assert.True(t, proto.Equal(sent[i], replayed[i]), "event %d replays as it was sent", i+1)
	}

	// The next message starts the agent again where it stopped.
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages",
		&hubloov1.SendMessageRequest{ClientMessageId: "33333333-3333-4333-8333-333333333333", Text: "Again"}, nil)
	third := untilTurnEnds(resumed)
	requireInOrder(t, third,
		`item user_message "Again"`,
		`item agent_text "Answer 1. Resumed `+agentSessionID+`."`,
		"item turn_ended",
	)
	requireConsecutive(t, events(append(caughtUp, third...)), cursor+1)
	ran = starts(t, cwd)
	require.Len(t, ran, 2)
	assert.Equal(t, agentSessionID, ran[1].GetResume())

	// 9. The session archived.
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/archive", &hubloov1.ArchiveSessionRequest{CommandId: "cmd_archive"}, nil)
	archived := resumed.until(isSession(func(s *hubloov1.Session) bool { return s.GetArchived() }))
	requireConsecutive(t, events(archived), events(third)[len(events(third))-1].GetSeq()+1)
	h.call(http.MethodGet, "/v1/sessions", nil, &listed)
	assert.Empty(t, listed.GetSessions())
	h.call(http.MethodGet, "/v1/sessions?include_archived=true", nil, &listed)
	require.Len(t, listed.GetSessions(), 1)
	assert.True(t, listed.GetSessions()[0].GetArchived())

	// 10. The service fingerprints the sessions the stream gave, the archived one included, as the
	// app does once it has applied every event up to the cursor of the fingerprint.
	check, _ := h.dial()
	frames := check.subscribe(0)
	compared := false
	for range 50 {
		more, fingerprint := check.fingerprint()
		frames = append(frames, more...)
		held := map[string]*hubloov1.Session{}
		var last int64
		for _, event := range events(frames) {
			last = event.GetSeq()
			if sess := event.GetSession(); sess != nil {
				held[sess.GetId()] = sess
			}
		}
		if fingerprint.GetCursor() != last {
			continue
		}
		sessions := make([]*hubloov1.Session, 0, len(held))
		for _, sess := range held {
			sessions = append(sessions, sess)
		}
		assert.Equal(t, hubloostream.SessionsDigest(sessions), fingerprint.GetSessions())
		compared = true
		break
	}
	assert.True(t, compared, "the stream caught up with the cursor of a fingerprint")
	resumed.sync()
	h.stop()

	for _, secret := range []string{envSecret, credentialSecret, settingsSecret} {
		assert.False(t, bytes.Contains(h.seen.Bytes(), []byte(secret)), "a secret left the service through the API or the stream")
		assert.False(t, bytes.Contains(h.logs.Bytes(), []byte(secret)), "a secret was logged")
	}
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
}

func TestASessionIsDoneOnceItsTurnEndsAndAQuestionARestartDropsIsTold(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: completeText, ClientMessageId: "44444444-4444-4444-8444-444444444444",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default"},
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()

	// complete_session: the session is done after the last words of the agent and its turn.
	completed := live.until(isSession(func(s *hubloov1.Session) bool {
		return s.GetState() == hubloov1.SessionState_SESSION_STATE_DONE
	}))
	requireInOrder(t, completed,
		`item user_message "Complete"`,
		"session WORKING",
		`item agent_text "Done."`,
		"item turn_ended",
		"session DONE",
	)
	for _, line := range describeAll(completed[:len(completed)-1]) {
		assert.NotContains(t, line, "session DONE", "done before the turn ends")
	}
	var got hubloov1.GetSessionResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID, nil, &got)
	assert.Equal(t, summary, got.GetSession().GetSummary())

	// A question the agent waits for when the service stops: the restart says it is lost.
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages",
		&hubloov1.SendMessageRequest{ClientMessageId: "55555555-5555-4555-8555-555555555555", Text: askText}, nil)
	asked := live.until(isSession(func(s *hubloov1.Session) bool { return len(s.GetPendingPermissions()) > 0 }))
	requireInOrder(t, asked, `item user_message "Ask"`, `session WORKING title="Complete"`,
		`session WAITING title="Complete" pending=per_ask`)
	h.stop()
	live.closed()
	h.start()

	h.call(http.MethodGet, "/v1/sessions/"+sessionID, nil, &got)
	assert.Equal(t, hubloov1.SessionState_SESSION_STATE_WAITING, got.GetSession().GetState())
	assert.Empty(t, got.GetSession().GetPendingPermissions())
	assert.Empty(t, got.GetSession().GetSummary(), "the summary spoke of an earlier turn")
	var items hubloov1.ListItemsResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, &items)
	last := items.GetItems()[len(items.GetItems())-1]
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_QUESTION_LOST, last.GetNotice().GetKind())
	h.stop()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
}

func TestAnAgentAtWorkWhenTheServiceRestartsGoesOnWithItsTurn(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: holdText, ClientMessageId: "66666666-6666-4666-8666-666666666666",
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()
	held := live.until(func(frame *hubloov1.ServerFrame) bool {
		return frame.GetEvent().GetItem().GetAgentText().GetText() == holding
	})
	requireInOrder(t, held, `item user_message "Hold"`, "session WORKING", `item agent_text "Working on it."`)
	// The fake agent keeps no conversation: one stands where Claude Code would keep it, for the
	// agent to resume.
	kept := filepath.Join(h.cfg.ClaudeProjectsDir, "-work")
	require.NoError(t, os.MkdirAll(kept, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(kept, starts(t, cwd)[0].GetSessionId()+".jsonl"), nil, 0o600))
	h.stop()
	live.closed()

	h.start()
	live, _ = h.dial()
	live.subscribe(0)
	wentOnFrames := untilTurnEnds(live)

	requireInOrder(t, wentOnFrames,
		`item notice CONTINUED_AFTER_RESTART`,
		`item agent_text "Went on with the turn."`,
		"item turn_ended",
		"session WAITING",
	)
	var items hubloov1.ListItemsResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, &items)
	var users []string
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m != nil {
			users = append(users, m.GetText())
		}
	}
	assert.Equal(t, []string{holdText}, users, "the conversation shows no message of the user for the request to go on")
	got := starts(t, cwd)
	require.Len(t, got, 2)
	assert.Equal(t, got[0].GetSessionId(), got[1].GetResume(), "the agent goes on in its own conversation")
	h.stop()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
}

func TestASessionStartsWithTheContextWindowItNames(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: completeText, ClientMessageId: "66666666-6666-4666-8666-666666666666",
		Settings: &hubloov1.SessionSettings{Model: "opus[1m]", PermissionMode: "default"},
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	assert.Equal(t, "opus[1m]", created.GetSession().GetSettings().GetModel())

	live.until(isSession(func(s *hubloov1.Session) bool {
		return s.GetState() == hubloov1.SessionState_SESSION_STATE_DONE
	}))

	// The agent is given the model as named, suffix included: the newer models run a million
	// tokens natively, and the suffix opts the older ones into it.
	ran := starts(t, cwd)
	require.Len(t, ran, 1)
	assert.Equal(t, "opus[1m]", ran[0].GetModel())
	h.stop()
}

func TestAModelLeftToTheMachineStartsTheAgentAgainWithoutOne(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: completeText, ClientMessageId: "77777777-7777-4777-8777-777777777777",
		Settings: &hubloov1.SessionSettings{Model: "sonnet", PermissionMode: "default"},
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()
	live.until(isSession(func(s *hubloov1.Session) bool {
		return s.GetState() == hubloov1.SessionState_SESSION_STATE_DONE
	}))
	// The fake agent keeps no conversation: one stands where Claude Code would keep it, for the
	// agent to resume.
	kept := filepath.Join(h.cfg.ClaudeProjectsDir, "-work")
	require.NoError(t, os.MkdirAll(kept, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(kept, starts(t, cwd)[0].GetSessionId()+".jsonl"), nil, 0o600))

	// The SDK would take no model for the default of the account: the agent starts again instead,
	// resuming its conversation with no model, which the runner sets to the model the settings of
	// the machine name (Claude Code would go back to the model the conversation last ran).
	model := ""
	var updated hubloov1.UpdateSessionResponse
	h.call(http.MethodPatch, "/v1/sessions/"+sessionID,
		&hubloov1.UpdateSessionRequest{SessionId: sessionID, Model: &model}, &updated)
	assert.Empty(t, updated.GetSession().GetSettings().GetModel())

	require.Eventually(t, func() bool { return len(starts(t, cwd)) == 2 }, 10*time.Second, 10*time.Millisecond)
	ran := starts(t, cwd)
	assert.Equal(t, "sonnet", ran[0].GetModel())
	assert.Empty(t, ran[1].GetModel())
	assert.Equal(t, ran[0].GetSessionId(), ran[1].GetResume(), "the agent resumes its conversation")
	h.stop()
}

func TestTheTextOfALongAnswerReachesTheStreamAsTheAgentWritesIt(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: streamText, ClientMessageId: "66666666-6666-4666-8666-666666666666",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default"},
	}
	h.call(http.MethodPost, "/v1/sessions", create, nil)

	// The agent writes its last word only once the first reached the stream: it fails otherwise.
	var streamed strings.Builder
	deltas, complete := 0, -1
	var tokens []int64
	ended := false
	live.until(func(frame *hubloov1.ServerFrame) bool {
		if delta := frame.GetLive().GetTextDelta(); delta != nil {
			if deltas == 0 {
				require.NoError(t, os.WriteFile(filepath.Join(cwd, streamGate), nil, 0o600))
			}
			deltas++
			assert.Equal(t, int64(streamed.Len()), delta.GetOffset())
			streamed.WriteString(delta.GetText())
		}
		if activity := frame.GetLive().GetActivity(); activity != nil && activity.GetPhase() != hubloov1.ActivityPhase_ACTIVITY_PHASE_SENDING {
			tokens = append(tokens, activity.GetOutputTokens())
		}
		if frame.GetEvent().GetItem().GetAgentText().GetText() == longAnswer && complete < 0 {
			complete = deltas
		}
		if frame.GetEvent().GetItem().GetTurnEnded() != nil {
			ended = true
		}
		return ended && frame.GetEvent().GetSession().GetState() == hubloov1.SessionState_SESSION_STATE_WAITING
	})

	words := strings.SplitAfter(longAnswer, " ")
	assert.Equal(t, len(words), deltas, "a delta for each word")
	assert.Equal(t, len(words), complete, "every delta before the answer completes")
	assert.Equal(t, longAnswer, streamed.String())
	// The tokens received grow as the text streams, up to the count of the API, never going down.
	require.NotEmpty(t, tokens)
	assert.True(t, slices.IsSorted(tokens), "the tokens received go down: %v", tokens)
	assert.Equal(t, int64(longAnswerTokens), tokens[len(tokens)-1], "the count of the API ends the turn: %v", tokens)
	h.stop()
}

func TestTheImagesOfAMessageReachTheAgentAndTheirPreviewsTheConversation(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	var shot bytes.Buffer
	require.NoError(t, png.Encode(&shot, image.NewGray(image.Rect(0, 0, 1000, 500))))
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: "What is wrong here?", ClientMessageId: "88888888-8888-4888-8888-888888888888",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default"},
		Images:   []*hubloov1.ImageAttachment{{MediaType: "image/png", Data: shot.Bytes()}},
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)

	saw := fmt.Sprintf("Saw image/png of %d bytes.", shot.Len())
	live.until(func(frame *hubloov1.ServerFrame) bool {
		return frame.GetEvent().GetItem().GetAgentText().GetText() == saw
	})
	var items hubloov1.ListItemsResponse
	h.call(http.MethodGet, "/v1/sessions/"+created.GetSession().GetId()+"/items", nil, &items)
	var message *hubloov1.UserMessage
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m != nil {
			message = m
		}
	}
	require.NotNil(t, message)
	assert.Equal(t, "What is wrong here?", message.GetText())
	require.Len(t, message.GetImages(), 1)
	preview := message.GetImages()[0]
	assert.Equal(t, "image/jpeg", preview.GetMediaType())
	assert.Equal(t, int32(1000), preview.GetWidth())
	assert.Equal(t, int32(500), preview.GetHeight())
	assert.Less(t, len(preview.GetData()), shot.Len(), "the conversation keeps a preview, not the image")
	h.stop()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
}

func TestTheGitStateFollowsTheAgentIntoAWorktreeWithinItsTurn(t *testing.T) {
	h := newHarness(t)
	// Git runs without the configuration of the machine, and in the folder as resolved, which the
	// service starts the agent in.
	repo := workspacetest.NewRepo(t)
	repo.Git("commit", "--quiet", "--allow-empty", "-m", "init")
	repo.Git("worktree", "add", "--quiet", movedTo, "-b", "feat/login")
	cwd := repo.Dir
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: moveText, ClientMessageId: "99999999-9999-4999-8999-999999999999",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default"},
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()

	// The agent started in the main working tree, then its cd moved it into the worktree within its
	// turn: the git state the app shows is the one of the worktree.
	frames := live.until(func(frame *hubloov1.ServerFrame) bool {
		git := frame.GetEvent().GetGit()
		return git.GetSessionId() == sessionID && git.GetWorktree() != ""
	})
	moved := frames[len(frames)-1].GetEvent().GetGit()
	assert.Equal(t, filepath.Join(cwd, movedTo), moved.GetCwd())
	assert.Equal(t, "feat/login", moved.GetBranch())
	assert.Equal(t, "login", moved.GetWorktree())
	var before []string
	for _, frame := range frames[:len(frames)-1] {
		if git := frame.GetEvent().GetGit(); git.GetSessionId() == sessionID {
			before = append(before, git.GetBranch())
		}
	}
	// The main working tree may be read more than once before the move, as the files the agent
	// writes in it change its state.
	require.NotEmpty(t, before)
	assert.Equal(t, []string{"main"}, slices.Compact(before), "the main working tree, as the session started")
	h.stop()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
}

func TestTheInspectorListsASubAgentOfTheBackgroundUntilItEnds(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: delegateText, ClientMessageId: "88888888-8888-4888-8888-888888888888",
		Settings: &hubloov1.SessionSettings{PermissionMode: "default"},
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()
	untilTurnEnds(live)

	// The turn is over, the sub-agent still at work: the inspector lists it, and the chat shows its
	// call running.
	require.Eventually(t, func() bool {
		rows := agentRows(h, sessionID)
		return len(rows) == 1 && rows[0].GetText() == agentTask && rows[0].GetStatus() == hubloov1.StatusKind_STATUS_KIND_RUNNING
	}, 10*time.Second, 10*time.Millisecond)
	call := agentCallOf(t, h, sessionID)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING, call.GetStatus())
	assert.Contains(t, call.GetOutput(), "agentId: "+agentTaskID)

	// It ends as the agent starts its next turn: the inspector no longer lists the agents.
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages",
		&hubloov1.SendMessageRequest{ClientMessageId: "99999999-9999-4999-8999-999999999999", Text: "Thanks"}, nil)
	untilTurnEnds(live)
	require.Eventually(t, func() bool { return agentRows(h, sessionID) == nil }, 10*time.Second, 10*time.Millisecond)
	assert.Equal(t, hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED, agentCallOf(t, h, sessionID).GetStatus())
	h.stop()
}

// agentRows returns the rows of the block of the agents of the inspector of a session, nil while
// it shows none.
func agentRows(h *harness, sessionID string) []*hubloov1.Row {
	var listed hubloov1.ListModulesResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID+"/modules", nil, &listed)
	for _, m := range listed.GetModules() {
		if m.GetModuleId() != "agents" || m.GetView().GetSection() == nil {
			continue
		}
		var rows []*hubloov1.Row
		for _, child := range m.GetView().GetSection().GetChildren() {
			rows = append(rows, child.GetRow())
		}
		return rows
	}
	return nil
}

// agentCallOf returns the call that started the sub-agent of the session.
func agentCallOf(t *testing.T, h *harness, sessionID string) *hubloov1.ToolCall {
	t.Helper()
	var items hubloov1.ListItemsResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, &items)
	for _, it := range items.GetItems() {
		if it.GetToolCall().GetToolUseId() == agentCall {
			return it.GetToolCall()
		}
	}
	require.Fail(t, "no call of the Agent tool")
	return nil
}

// busySession starts a session whose agent is busy, sends two messages that wait in its queue,
// and returns its id once both wait.
func busySession(t *testing.T, h *harness, live *stream, cwd string) string {
	t.Helper()
	create := &hubloov1.CreateSessionRequest{Cwd: cwd, Text: busyText, ClientMessageId: "77777777-7777-4777-8777-777777777777"}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()
	live.until(func(frame *hubloov1.ServerFrame) bool {
		return frame.GetEvent().GetItem().GetAgentText().GetText() == holding
	})
	for _, text := range []string{"First waiting", "Second waiting"} {
		send := &hubloov1.SendMessageRequest{SessionId: sessionID, ClientMessageId: "msg_" + text[:1], Text: text}
		h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages", send, nil)
	}
	waiting := 0
	live.until(func(frame *hubloov1.ServerFrame) bool {
		if frame.GetEvent().GetItem().GetUserMessage().GetQueued() {
			waiting++
		}
		return waiting == 2
	})
	return sessionID
}

// waits counts the frames of a session that waits for the user.
func waits(frames []*hubloov1.ServerFrame) int {
	n := 0
	for _, line := range describeAll(frames) {
		if strings.HasPrefix(line, "session WAITING") {
			n++
		}
	}
	return n
}

// usersOf returns the messages of the user of a session, each with whether it still waits.
func usersOf(h *harness, sessionID string) []string {
	var items hubloov1.ListItemsResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, &items)
	var users []string
	for _, it := range items.GetItems() {
		if m := it.GetUserMessage(); m != nil {
			line := m.GetText()
			if m.GetQueued() {
				line += " (queued)"
			}
			users = append(users, line)
		}
	}
	return users
}

func TestAMessageSentNowReachesTheAgentAtOnceWithTheOthersWaiting(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	sessionID := busySession(t, h, live, cwd)

	var sent hubloov1.SendMessageNowResponse
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages/msg_S/send-now",
		&hubloov1.SendMessageNowRequest{}, &sent)
	frames := untilTurnEnds(live)

	assert.True(t, sent.GetSent())
	assert.Equal(t, 1, waits(frames), "the session waits for the user once the messages waiting were answered")
	requireInOrder(t, frames,
		"item turn_ended",
		`item user_message "First waiting"`,
		`item user_message "Second waiting"`,
		`item agent_text "Took First waiting, Second waiting."`,
		"item turn_ended",
		"session WAITING",
	)
	assert.Equal(t, []string{busyText, "First waiting", "Second waiting"}, usersOf(h, sessionID))
	told, err := os.ReadFile(filepath.Join(cwd, controls))
	require.NoError(t, err)
	assert.Equal(t, "send-now msg_S\n", string(told), "a send now is no stop")
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages/msg_S/send-now",
		&hubloov1.SendMessageNowRequest{}, &sent)
	assert.False(t, sent.GetSent(), "the agent took it")
	h.stop()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
}

func TestAStopSendsTheMessagesWaitingNext(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	sessionID := busySession(t, h, live, cwd)

	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/interrupt", &hubloov1.InterruptSessionRequest{
		CommandId: "cmd_stop", QueuedClientMessageIds: []string{"msg_F", "msg_S"},
	}, nil)
	frames := untilTurnEnds(live)

	requireInOrder(t, frames,
		"item turn_ended",
		`item user_message "First waiting"`,
		`item user_message "Second waiting"`,
		`item agent_text "Took First waiting, Second waiting."`,
		"item turn_ended",
		"session WAITING",
	)
	assert.Equal(t, 1, waits(frames), "the session waits for the user once the messages waiting were answered")
	assert.Equal(t, []string{busyText, "First waiting", "Second waiting"}, usersOf(h, sessionID))
	told, err := os.ReadFile(filepath.Join(cwd, controls))
	require.NoError(t, err)
	assert.Equal(t, "interrupt msg_F msg_S\n", string(told))
	h.stop()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
}

// cardOf returns the card the last item of the session that holds one shows.
func cardOf(t *testing.T, h *harness, sessionID string) *hubloov1.Card {
	t.Helper()
	var items hubloov1.ListItemsResponse
	h.call(http.MethodGet, "/v1/sessions/"+sessionID+"/items", nil, &items)
	for _, it := range slices.Backward(items.GetItems()) {
		if it.GetCard() != nil {
			return it.GetCard()
		}
	}
	require.FailNow(t, "the session shows no card")
	return nil
}

func TestAChoiceWaitsForTheUserAndARestartLosesIt(t *testing.T) {
	h := newHarness(t)
	cwd := t.TempDir()
	h.start()
	live, _ := h.dial()
	live.subscribe(0)
	create := &hubloov1.CreateSessionRequest{
		Cwd: cwd, Text: chooseText, ClientMessageId: "77777777-7777-4777-8777-777777777777",
	}
	var created hubloov1.CreateSessionResponse
	h.call(http.MethodPost, "/v1/sessions", create, &created)
	sessionID := created.GetSession().GetId()

	// The agent asks: the session waits for the user, the card shows the question.
	asked := live.until(isSession(func(s *hubloov1.Session) bool { return s.GetState() == hubloov1.SessionState_SESSION_STATE_WAITING }))
	requireInOrder(t, asked, `item user_message "Choose"`, "session WORKING", "item *hubloov1.Item_Card", "session WAITING")
	waiting := cardOf(t, h, sessionID)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_WAITING, waiting.GetState())
	assert.Equal(t, chosenQuestion, waiting.GetTitle())

	// The user picks an option: the tool returns it to the agent, which says so, and the turn ends.
	answer := &hubloov1.AnswerCardRequest{
		Answer:    &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Choice{Choice: &hubloov1.ChoiceAnswer{Picked: []int32{0}}}},
		CommandId: "cmd_choose",
	}
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/cards/"+waiting.GetCardId()+"/answer", answer, nil)
	answered := untilTurnEnds(live)
	requireInOrder(t, answered, "item *hubloov1.Item_Card", `item agent_text "`+chosenSaid+`The user chose: `+chosenOption+`"`, "item turn_ended", "session WAITING")
	done := cardOf(t, h, sessionID)
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, done.GetState())
	assert.Equal(t, []int32{0}, done.GetAnswer().GetChoice().GetPicked())

	// An answer that arrives once the card no longer waits changes nothing.
	req, err := http.NewRequestWithContext(t.Context(), http.MethodPost, "http://hubloo/v1/sessions/"+sessionID+"/cards/"+waiting.GetCardId()+"/answer",
		strings.NewReader(`{"answer":{"choice":{"picked":[0]}}}`))
	require.NoError(t, err)
	resp, err := h.client().Do(req)
	require.NoError(t, err)
	_ = resp.Body.Close()
	assert.Equal(t, http.StatusConflict, resp.StatusCode)

	// A second choice waits when the service stops: the restart finds the card waiting for a tool
	// that no longer waits, and loses it, never answers it.
	h.call(http.MethodPost, "/v1/sessions/"+sessionID+"/messages",
		&hubloov1.SendMessageRequest{ClientMessageId: "88888888-8888-4888-8888-888888888888", Text: chooseText}, nil)
	var second string
	live.until(func(frame *hubloov1.ServerFrame) bool {
		c := frame.GetEvent().GetItem().GetCard()
		if c == nil || c.GetCardId() == waiting.GetCardId() || c.GetState() != hubloov1.CardState_CARD_STATE_WAITING {
			return false
		}
		second = c.GetCardId()
		return true
	})
	// The fake agent keeps no conversation: one stands where Claude Code would keep it, for the
	// agent the restart starts again to resume.
	kept := filepath.Join(h.cfg.ClaudeProjectsDir, "-work")
	require.NoError(t, os.MkdirAll(kept, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(kept, starts(t, cwd)[0].GetSessionId()+".jsonl"), nil, 0o600))
	h.stop()
	live.closed()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
	h.start()

	// The item, as the app lists it.
	lost := cardOf(t, h, sessionID)
	assert.Equal(t, second, lost.GetCardId())
	assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, lost.GetState())
	assert.Nil(t, lost.GetAnswer())
	// The card as the stream replays it to an app that connects.
	again, _ := h.dial()
	var replayed hubloov1.CardState
	for _, event := range events(again.subscribe(0)) {
		if c := event.GetItem().GetCard(); c.GetCardId() == second {
			replayed = c.GetState()
		}
	}
	assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, replayed)
	h.stop()
	assert.NotContains(t, string(h.logs.Bytes()), `"level":"error"`)
	// The record of the card, which the stopped service no longer holds open.
	assert.Equal(t, hubloov1.CardState_CARD_STATE_LOST, cardRecordState(t, h, sessionID, second))
	assert.Equal(t, hubloov1.CardState_CARD_STATE_ANSWERED, cardRecordState(t, h, sessionID, waiting.GetCardId()), "the first card stays answered")
}

// cardRecordState reads the state of a card in the index of the database of the stopped service.
func cardRecordState(t *testing.T, h *harness, sessionID, cardID string) hubloov1.CardState {
	t.Helper()
	key, err := keystorefile.New(h.cfg.KeyPath()).Key(t.Context())
	require.NoError(t, err)
	db, err := sqlite.Open(t.Context(), h.cfg.DatabasePath(), key)
	require.NoError(t, err)
	defer func() { require.NoError(t, db.Close()) }()
	var state int32
	require.NoError(t, db.QueryRowContext(t.Context(), "SELECT state FROM cards WHERE session_id = ? AND card_id = ?", sessionID, cardID).Scan(&state))
	return hubloov1.CardState(state)
}
