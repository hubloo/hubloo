package claudecode

import (
	"cmp"
	"encoding/json"
	"maps"
	"math"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/durationpb"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// AgentToolsServer is the name of the MCP server through which the runner gives the agent the
// tools of hubloo; the agent sees them as mcp__<server>__<tool>.
const AgentToolsServer = "hubloo"

// taskTools are the tools of the tasks of the agent, which belong to the inspector, never to the
// conversation.
var taskTools = map[string]bool{
	"TodoWrite":  true,
	"TaskCreate": true,
	"TaskUpdate": true,
	"TaskGet":    true,
	"TaskList":   true,
}

// planTool is the tool through which the agent proposes its plan.
const planTool = "ExitPlanMode"

// toolSearchTool is the tool the agent loads the definitions of deferred tools with.
const toolSearchTool = "ToolSearch"

// modelPhases are the phases in which the agent waits for the model, the only ones that stall.
var modelPhases = map[hubloov1.ActivityPhase]bool{
	hubloov1.ActivityPhase_ACTIVITY_PHASE_SENDING:   true,
	hubloov1.ActivityPhase_ACTIVITY_PHASE_THINKING:  true,
	hubloov1.ActivityPhase_ACTIVITY_PHASE_RECEIVING: true,
}

// fileTools are the tools whose result may carry the patch they applied to a file.
var fileTools = map[string]bool{"Edit": true, "Write": true, "MultiEdit": true}

// translator turns what a runner says into the updates of a session. It is a pure state machine,
// called by one goroutine at a time; the items it emits are copies, safe to keep.
type translator struct {
	sessionID  string
	now        func() time.Time
	newID      func() string
	stallAfter time.Duration
	// hiddenTools are the tools whose calls never show in the conversation, besides the tasks, and
	// waitingTools those of them whose calls wait for the user.
	hiddenTools, waitingTools map[string]bool
	// cwd is the folder the agent last said it works in.
	cwd string

	out []executor.Update

	executorSessionID string
	model             string
	state             hubloov1.SessionState
	working           bool
	lastFrame         time.Time
	stopping          bool
	ended             bool
	// stamps says the agent stamps the messages of the user it takes.
	stamps bool
	// compactingSince is when the agent began to compact its conversation, which may take minutes
	// without a frame; zero while it does not.
	compactingSince time.Time
	// compaction is the notice of the compaction the agent last made, until the summary it wrote
	// completes it.
	compaction *hubloov1.Item
	// cache is what the last call of the agent itself left in the cache of the model, and
	// idleCompaction what the settings of the agent allow of a compaction while it is idle, nil
	// until the runner says.
	cache          modelCache
	idleCompaction *runnerv1.IdleCompaction
	// idle is the key of the message through which the service had the idle agent compact its
	// conversation, until that turn ends; quiet says the turn runs unseen: the session keeps its
	// state, and the turn shows as one of the agent only once the user writes during it.
	idle  string
	quiet bool
	// woken says a task of the agent ended while it waited: the agent takes a turn of its own to
	// read how, which shows only once the API begins to answer it.
	woken bool

	activity activity
	sent     activity
	// sentAt is when the activity last went out: a change of its tokens alone waits for
	// activityTokenInterval after it.
	sentAt      time.Time
	stalledFrom hubloov1.ActivityPhase
	// The tokens of the turn: those of its finished requests, and the output of the one streaming.
	messageOutput int64
	// What the output of the message streaming is estimated from until its usage comes: the output
	// its start reported, the estimate of its thinking and the characters it streamed since.
	startOutput, thinkingEstimate, streamedChars int64

	users  map[string]*hubloov1.Item
	queued []string
	// queuedNow is how many of the messages queued, at its head, were sent now.
	queuedNow int
	// unacked holds the keys of the messages of the user the agent has not said it took, in the
	// order they were given.
	unacked []string
	// turnTook holds the keys of the messages the agent said it took into the turn under way, the
	// one that opened it first.
	turnTook []string
	// opener is the key of the message of the user that opened the turn under way, until the agent
	// shows it took it; openerLeft says it left before, so that no result ends the turn.
	opener     string
	openerLeft bool
	tools      map[string]*hubloov1.Item
	running    []string
	hidden     map[string]bool
	refused    map[string]bool
	streams    map[string]*stream
	// byMessage holds, by uuid of a message of the agent, the items it produced, to withdraw them
	// when a later message supersedes it.
	byMessage map[string][]*hubloov1.Item
	// tasks are the tasks of the agent, and taskCalls the calls that change them, by tool_use_id.
	tasks     []executor.Task
	taskCalls map[string]taskCall
	// background holds, by task_id, the tasks the agent runs or ran in the background, and those
	// it may send there, of the process of the agent that runs now.
	background map[string]*backgroundTask
	// launched holds, by the id of its agent, the tool_use_id of each call that started a sub-agent
	// in the background: such a call runs until its agent ends, long after its result came.
	launched map[string]string
	// streamed holds, by message of the API, the text items streamed but not yet completed.
	streamed    map[string][]*hubloov1.Item
	permissions map[string]permission
	// contextTokens are the tokens the last call of the agent itself read and wrote, and
	// contextModel its model; usage is the usage last reported.
	contextTokens int64
	contextModel  string
	usage         executor.Usage
	// limits are the limits of the subscription, by kind.
	limits map[string]executor.Limit
	// retried is why the last call of the turn the agent retried failed, which qualifies the
	// failure the turn ends on when the agent does not.
	retried hubloov1.ApiErrorKind
}

// modelCache is what the last call of the agent itself left in the cache of the model.
type modelCache struct {
	// messageID is the message of the API the call answers with, and at when the API began to
	// answer it: the cache lives on from then.
	messageID string
	at        time.Time
	// ttl is how long the cache lives without another call, as the last call that wrote to it
	// asked; zero until a call wrote.
	ttl time.Duration
	// spent says the conversation was compacted since the call, or the service already decided
	// whether to compact it: nothing is left to keep warm, or to decide, until the next call.
	spent bool
}

// The compaction of the conversation of an idle agent, as Claude Code makes it in a terminal: nine
// tenths into the hour its cache lives, the user is likely away, and the compaction still reads
// the cache. A clock that comes more than idleCompactionLate past that, as a Mac that slept, finds
// a cache that may be gone: compacting would write it all again at full price, as the next message
// of the user would. A cache of five minutes is never kept: the user may only have paused.
const (
	idleCompactionTTL   = time.Hour
	idleCompactionShare = 0.9
	idleCompactionLate  = time.Minute
	// idleCompactionText is the command of Claude Code that compacts the conversation.
	idleCompactionText = "/compact"
)

// activity is what the activity line shows.
type activity struct {
	phase                     hubloov1.ActivityPhase
	tool                      string
	since                     time.Time
	inputTokens, outputTokens int64
	retry                     apiRetry
	// compactingSince is when the agent began to compact its conversation, zero while it does not.
	compactingSince time.Time
}

// longestRetryWait bounds the waits the agent tells of a retry: one longer is a number it got
// wrong, left out rather than overflow a duration.
const longestRetryWait = 24 * time.Hour

// apiRetry is a call to the API the agent retries; attempt is zero when none.
type apiRetry struct {
	attempt, maxRetries int32
	kind                hubloov1.ApiErrorKind
	// at is when the agent makes the retry, zero when it did not say.
	at time.Time
	// status is the HTTP status of the failed call, zero when no answer came.
	status int32
	// noResponseAfter is how long the failed call waited for the API to start answering before it
	// gave up, zero when it did not give up on a silent API.
	noResponseAfter time.Duration
}

// stream is the message the API is streaming for one agent.
type stream struct {
	messageID string
	texts     map[int]*hubloov1.Item
}

// permission is a pending permission request, the tool call it belongs to and the permission
// updates the agent suggests to allow it from now on, in JSON.
type permission struct {
	request         *hubloov1.PermissionRequest
	toolUseID       string
	suggestionsJSON string
}

func newTranslator(
	sessionID string, now func() time.Time, newID func() string, stallAfter time.Duration,
	hiddenTools, waitingTools map[string]bool,
) *translator {
	return &translator{
		hiddenTools:  hiddenTools,
		waitingTools: waitingTools,
		sessionID:    sessionID,
		now:          now,
		newID:        newID,
		stallAfter:   stallAfter,
		activity:     activity{phase: hubloov1.ActivityPhase_ACTIVITY_PHASE_IDLE},
		sent:         activity{phase: hubloov1.ActivityPhase_ACTIVITY_PHASE_IDLE},
		users:        map[string]*hubloov1.Item{},
		tools:        map[string]*hubloov1.Item{},
		hidden:       map[string]bool{},
		refused:      map[string]bool{},
		streams:      map[string]*stream{},
		streamed:     map[string][]*hubloov1.Item{},
		byMessage:    map[string][]*hubloov1.Item{},
		taskCalls:    map[string]taskCall{},
		background:   map[string]*backgroundTask{},
		launched:     map[string]string{},
		permissions:  map[string]permission{},
		limits:       map[string]executor.Limit{},
	}
}

// started is the first update of a run.
func (t *translator) started() []executor.Update {
	t.setState(hubloov1.SessionState_SESSION_STATE_STARTING)
	return t.flush()
}

// userSent records a message of the user given to the agent under key, the identifier the agent
// echoes when it takes it, with the previews of its images. It reports false for a message
// already given.
func (t *translator) userSent(
	key, clientMessageID, text string, previews ...*hubloov1.ImagePreview,
) ([]executor.Update, bool) {
	if _, ok := t.users[key]; ok {
		return nil, false
	}
	// The user writes while the agent compacts its conversation unseen: the message waits behind
	// the compaction, which the session now shows as a turn of the agent.
	if t.quiet {
		t.quiet = false
		t.setState(hubloov1.SessionState_SESSION_STATE_WORKING)
	}
	item := t.newItem("")
	item.Content = &hubloov1.Item_UserMessage{UserMessage: &hubloov1.UserMessage{
		ClientMessageId: clientMessageID, Text: text, Queued: t.working, Unacknowledged: true,
		Images: previews,
	}}
	t.users[key] = item
	t.unacked = append(t.unacked, key)
	t.upsert(item)
	if t.working {
		t.queued = append(t.queued, key)
	} else {
		t.opener = key
		t.beginTurn()
	}
	return t.flush(), true
}

// continued records the request to go on with a cut turn, given to the agent under key: it opens
// a turn as a message of the user does, or waits in the queue of the agent while it works, but
// the conversation shows no item for it. Nothing follows it in the queue: the agent stamps it as
// it takes it, and a message given after it waits for the turn it opens.
func (t *translator) continued(key string) []executor.Update {
	if !t.working {
		t.opener = key
		t.beginTurn()
	}
	return t.flush()
}

// idleCompactionDue tells whether the service should have the agent compact its conversation now,
// as Claude Code does in a terminal: the settings of the agent allow it; the agent is idle, with
// no message nor question waiting; its context fills at least the tokens the settings ask; its
// cache lives an hour, nine tenths of which went by since its last call without a compaction; and
// no limit of the subscription is near. It answers true once per call at most: whatever it
// answers once the time came holds until the next call.
func (t *translator) idleCompactionDue(now time.Time) bool {
	if !t.idleCompaction.GetAllowed() || t.working || t.woken || t.ended || t.stopping ||
		t.state != hubloov1.SessionState_SESSION_STATE_WAITING || len(t.permissions) > 0 ||
		len(t.queued) > 0 || len(t.unacked) > 0 || t.opener != "" {
		return false
	}
	c := t.cache
	if c.spent || c.at.IsZero() || c.ttl != idleCompactionTTL || t.contextTokens < t.idleCompaction.GetMinTokens() {
		return false
	}
	// The cache expires by the clock of the API, which goes on while the Mac sleeps; the monotonic
	// clock of a Mac stops meanwhile, so the time is read from the wall clock alone.
	now = now.Round(0)
	due := c.at.Add(time.Duration(float64(c.ttl) * idleCompactionShare))
	if now.Before(due) {
		return false
	}
	t.cache.spent = true
	return now.Sub(due) <= idleCompactionLate && !t.nearLimit(now)
}

// nearLimit tells whether a limit of the subscription that has not reset yet is close or reached:
// a compaction would spend what is left of it on a summary the user may never need.
func (t *translator) nearLimit(now time.Time) bool {
	for _, limit := range t.limits {
		near := limit.Status == executor.LimitWarning || limit.Status == executor.LimitReached
		if near && (limit.Reset.IsZero() || limit.Reset.After(now)) {
			return true
		}
	}
	return false
}

// compactingWhileIdle records the compaction the service gave the idle agent under key: it opens a
// turn as continued does, so that a message of the user given meanwhile waits behind it, but the
// turn runs unseen, the session waiting as it was, until the user writes.
func (t *translator) compactingWhileIdle(key string) []executor.Update {
	t.idle, t.quiet = key, true
	t.opener = key
	t.beginTurn()
	return t.flush()
}

// next puts the message of the user under key, sent now, before the messages queued but after
// those sent now before it, where the runner puts it; one no longer waiting stays out of it.
func (t *translator) next(key string) {
	index := slices.Index(t.queued, key)
	if index < t.queuedNow {
		return
	}
	t.queued = slices.Insert(slices.Delete(t.queued, index, index+1), t.queuedNow, key)
	t.queuedNow++
}

// drop takes the messages of the user under keys out of the queue, or out of the turn they opened
// before the agent took them, as a rewind dropped them, and returns their ClientMessageID; once
// dropped, a message may be given again.
func (t *translator) drop(keys []string) []string {
	var dropped []string
	for _, key := range keys {
		index := slices.Index(t.queued, key)
		if index < 0 && (key != t.opener || !slices.Contains(t.unacked, key)) {
			continue
		}
		if index >= 0 {
			t.queued = slices.Delete(t.queued, index, index+1)
			if index < t.queuedNow {
				t.queuedNow--
			}
		}
		if key == t.opener {
			t.opener, t.openerLeft = "", true
		}
		if id := t.users[key].GetUserMessage().GetClientMessageId(); id != "" {
			dropped = append(dropped, id)
		}
		t.unacked = slices.DeleteFunc(t.unacked, func(k string) bool { return k == key })
		delete(t.users, key)
	}
	return dropped
}

// takeBack takes the message of the user under key out of the queue as the user asked, and says
// so; nothing when it no longer waits there.
func (t *translator) takeBack(key string) []executor.Update {
	item := t.users[key]
	for _, id := range t.drop([]string{key}) {
		t.out = append(t.out, executor.Withdrawn{ClientMessageID: id, ItemID: item.GetId()})
	}
	t.endLeftTurn()
	return t.flush()
}

// endLeftTurn ends the turn whose opening message left before the agent took it: no result will
// end it.
func (t *translator) endLeftTurn() {
	if !t.openerLeft {
		return
	}
	t.openerLeft = false
	if t.working {
		t.endTurn(false)
	}
}

// dropped takes out of the queue the message of the user under key the agent let go before it
// took it: withdrawn as the user asked, or to be given again.
func (t *translator) dropped(key string, withdrawn bool) {
	if _, ok := t.users[key]; !ok {
		// A request to go on with a cut turn has no item: only the turn it opened ends with it.
		if key != "" && key == t.opener {
			t.opener, t.openerLeft = "", true
			t.endLeftTurn()
		}
		return
	}
	if withdrawn {
		t.out = append(t.out, t.takeBack(key)...)
		return
	}
	item := t.users[key]
	m := item.GetUserMessage()
	for _, id := range t.drop([]string{key}) {
		t.out = append(t.out, executor.Untaken{
			ClientMessageID: id, ItemID: item.GetId(), Text: m.GetText(), Images: m.GetImages(),
		})
	}
	t.endLeftTurn()
}

// knows tells whether a message of the user was already given to the agent.
func (t *translator) knows(clientMessageID string) bool {
	_, ok := t.keyOf(clientMessageID)
	return ok
}

// keyOf returns the identifier the agent was given the message of the user clientMessageID under:
// the one of the app, or one of its own for a message given again; false when it was not given it.
func (t *translator) keyOf(clientMessageID string) (string, bool) {
	if clientMessageID == "" {
		return "", false
	}
	if _, ok := t.users[clientMessageID]; ok {
		return clientMessageID, true
	}
	for key, item := range t.users {
		if item.GetUserMessage().GetClientMessageId() == clientMessageID {
			return key, true
		}
	}
	return "", false
}

// pendingPermission returns the permission request that waits for its answer under requestID.
func (t *translator) pendingPermission(requestID string) (permission, bool) {
	p, ok := t.permissions[requestID]
	return p, ok
}

// answered records the answer of the user to a permission request.
func (t *translator) answered(requestID string, allow bool) []executor.Update {
	t.resolve(requestID, allow, !allow)
	return t.flush()
}

// resolve takes a permission request out of those pending; refused marks its tool call as refused
// by the user.
func (t *translator) resolve(requestID string, allow, refused bool) {
	p, ok := t.permissions[requestID]
	if !ok {
		return
	}
	delete(t.permissions, requestID)
	if refused && p.toolUseID != "" {
		t.refused[p.toolUseID] = true
	}
	t.out = append(t.out, executor.PermissionResolved{Request: p.request, Allowed: allow})
	if allow && !t.awaitsUser(p.toolUseID) {
		now := t.now()
		t.startAt(p.toolUseID, &now)
	}
	if t.working && len(t.permissions) == 0 {
		t.lastFrame = t.now()
		t.setState(hubloov1.SessionState_SESSION_STATE_WORKING)
	}
}

// tick decides whether the agent stalled: it works, no question waits, and nothing came from the
// model for stallAfter. A running tool is never stalled, a build may run for minutes, nor is a
// compaction. It also sends the tokens of the activity a quiet agent left waiting.
func (t *translator) tick(now time.Time) []executor.Update {
	if t.working && t.current() != t.sent && now.Sub(t.lastFrame) < t.stallAfter {
		return t.flush()
	}
	if !t.working || !t.compactingSince.IsZero() || len(t.permissions) > 0 || now.Sub(t.lastFrame) < t.stallAfter {
		return nil
	}
	if modelPhases[t.activity.phase] {
		t.stalledFrom = t.activity.phase
		t.activity.phase = hubloov1.ActivityPhase_ACTIVITY_PHASE_STALLED
	}
	return t.flush()
}

// event translates an event of the runner.
func (t *translator) event(ev *runnerv1.Event) []executor.Update {
	if t.ended {
		return nil
	}
	switch e := ev.GetEvent().(type) {
	case *runnerv1.Event_Ready:
		if t.state == hubloov1.SessionState_SESSION_STATE_STARTING {
			t.setState(hubloov1.SessionState_SESSION_STATE_WAITING)
		}
	case *runnerv1.Event_AgentMessage:
		t.message([]byte(e.AgentMessage.GetJson()))
	case *runnerv1.Event_PermissionRequest:
		t.permissionRequested(e.PermissionRequest)
	case *runnerv1.Event_PermissionCancelled:
		// The agent no longer waits for the answer, as when its turn was interrupted.
		t.resolve(e.PermissionCancelled.GetRequestId(), false, false)
	case *runnerv1.Event_PermissionModeChanged:
		t.out = append(t.out, executor.ModeChanged{Mode: e.PermissionModeChanged.GetMode()})
	case *runnerv1.Event_MessageDropped:
		t.dropped(e.MessageDropped.GetMessageId(), e.MessageDropped.GetWithdrawn())
	case *runnerv1.Event_WorkingFolder:
		t.workIn(e.WorkingFolder.GetCwd())
	case *runnerv1.Event_IdleCompaction:
		t.idleCompaction = e.IdleCompaction
	case *runnerv1.Event_Exited:
		return t.exited(runnerExit(e.Exited))
	}
	return t.flush()
}

// workIn records the folder the agent says it works in, as a turn starts or once one of its tool
// calls ends, and says so when it moved.
func (t *translator) workIn(cwd string) {
	if cwd != "" && cwd != t.cwd {
		t.cwd = cwd
		t.out = append(t.out, executor.CwdChanged{Cwd: cwd})
	}
}

// unknownExit stands for what the runner said of an exit whose reason the service does not know.
const unknownExit = "the runner exited with an unknown reason"

// runnerExit returns the reason and the error of what the runner said of its exit. Only a failure,
// or a stop the agent failed on its way out of, keeps the text of the runner, which the service
// shows nowhere and never logs; any other reason ends lost with a fixed text, since the logs carry
// the error of a lost run.
func runnerExit(e *runnerv1.Exited) (reason, why string) {
	switch reason := e.GetReason(); reason {
	case executor.ExitFailed, executor.ExitStopped:
		return reason, e.GetError()
	case executor.ExitDone:
		return reason, ""
	}
	return executor.ExitLost, unknownExit
}

// stop records that the run was asked to stop, so that a runner that then goes away was stopped,
// not lost.
func (t *translator) stop() {
	t.stopping = true
}

// lost ends a run whose runner went away without a word.
func (t *translator) lost(why string) []executor.Update {
	return t.exited(executor.ExitLost, why)
}

// exited ends the run. Exited is its last update and comes once: what the runner says afterwards
// is ignored.
func (t *translator) exited(reason, why string) []executor.Update {
	if t.ended {
		return nil
	}
	t.ended = true
	failedWhileStopping := false
	switch {
	// A stop the service asked for ends as stopped whatever the runner says: it ends as done once
	// its input is closed, which is how a stop reaches it, and an agent that fails or goes away
	// meanwhile was stopped all the same. A runner that stopped with an error failed on its way out.
	case t.stopping:
		failedWhileStopping = reason == executor.ExitFailed || reason == executor.ExitStopped && why != ""
		reason, why = executor.ExitStopped, ""
	case reason == executor.ExitStopped, reason == executor.ExitDone:
		why = ""
	case reason == executor.ExitFailed:
	default:
		reason = executor.ExitLost
	}
	t.finishStreamed()
	t.dropPermissions()
	t.endCalls()
	t.endBackground()
	t.working = false
	t.idle, t.quiet = "", false
	t.compacting(false)
	t.activity = activity{phase: hubloov1.ActivityPhase_ACTIVITY_PHASE_IDLE, since: t.activity.since}
	var cause error
	if reason == executor.ExitFailed && strings.Contains(why, conversationNotFound) {
		cause = executor.ErrConversationNotFound
	}
	return append(t.flush(), executor.Exited{
		Reason: reason, Error: why, Cause: cause, FailedWhileStopping: failedWhileStopping,
	})
}

// conversationNotFound is what Claude Code says when it finds no conversation to resume under
// the identifier it was given.
const conversationNotFound = "No conversation found with session ID"

func (t *translator) permissionRequested(p *runnerv1.PermissionRequest) {
	if p.GetRequestId() == "" {
		return
	}
	request := permissionRequest(p)
	t.permissions[p.GetRequestId()] = permission{
		request: request, toolUseID: p.GetToolUseId(), suggestionsJSON: p.GetSuggestionsJson(),
	}
	t.startAt(p.GetToolUseId(), nil)
	t.out = append(t.out, executor.PermissionPending{Request: proto.CloneOf(request)})
	t.setState(hubloov1.SessionState_SESSION_STATE_WAITING)
}

// message translates a message of the SDK; one it does not know, or cannot read, changes nothing.
func (t *translator) message(raw []byte) {
	var envelope struct {
		Type    string `json:"type"`
		Subtype string `json:"subtype"`
	}
	if json.Unmarshal(raw, &envelope) != nil {
		return
	}
	var m sdkMessage
	switch envelope.Type {
	case "assistant", "user", "stream_event", "result", "system", "rate_limit_event":
		if json.Unmarshal(raw, &m) != nil {
			return
		}
	case "tool_progress":
		if json.Unmarshal(raw, &m) == nil {
			t.progressed(&m)
		}
		t.frame()
		return
	case "command_lifecycle":
		// The queue of the agent changes as the user writes, whether the model answers or not: no
		// frame of the agent.
		if json.Unmarshal(raw, &m) == nil {
			t.lifecycle(&m)
		}
		return
	default:
		return
	}
	t.frame()
	if envelope.Type != "system" && envelope.Type != "rate_limit_event" && !m.failed() {
		// The model answers: the call the agent retried went through.
		t.activity.retry = apiRetry{}
		t.retried = hubloov1.ApiErrorKind_API_ERROR_KIND_UNSPECIFIED
	}
	if envelope.Type == "result" && t.ownTurn(&m) {
		t.ownTurnEnded(&m)
		return
	}
	if envelope.Type == "assistant" || envelope.Type == "stream_event" || envelope.Type == "result" {
		// The agent answers: it took the message that opened its turn.
		t.opener = ""
	}
	switch envelope.Type {
	case "assistant":
		t.assistant(&m)
	case "user":
		t.user(&m)
	case "stream_event":
		t.streamEvent(&m)
	case "result":
		t.result(&m)
	case "system":
		t.system(&m, raw)
	case "rate_limit_event":
		t.rateLimit(m.RateLimitInfo)
	}
}

// frame records that the agent said something, which ends a stall.
func (t *translator) frame() {
	t.lastFrame = t.now()
	if t.activity.phase == hubloov1.ActivityPhase_ACTIVITY_PHASE_STALLED {
		t.activity.phase = t.stalledFrom
	}
}

func (t *translator) system(m *sdkMessage, raw []byte) {
	switch m.Subtype {
	case "init":
		if m.SessionID != "" && (m.SessionID != t.executorSessionID || m.Model != t.model) {
			t.executorSessionID, t.model = m.SessionID, m.Model
			t.out = append(t.out, executor.ExecutorSessionKnown{ExecutorSessionID: m.SessionID, Model: m.Model})
		}
		t.workIn(m.Cwd)
	case "session_state_changed":
		switch m.State {
		case "running":
			t.beginTurn()
		case "idle":
			// The result already ended the turn, unless the agent stopped without one.
			if t.working {
				t.endTurn(false)
			}
		}
	case "status":
		t.compacting(m.Status == "compacting")
		if m.Status != "" && t.working {
			t.setPhase(hubloov1.ActivityPhase_ACTIVITY_PHASE_SENDING, "")
		}
	case "thinking_tokens":
		if t.working {
			t.setPhase(hubloov1.ActivityPhase_ACTIVITY_PHASE_THINKING, "")
			t.thinkingEstimate = max(t.thinkingEstimate, m.EstimatedTokens)
			t.estimateOutput()
		}
	case "compact_boundary":
		// A sub-agent compacts a conversation of its own, not the one the user reads.
		if m.ParentToolUseID == "" {
			t.cache.spent = true
			t.compacted()
		}
	case "permission_denied":
		t.refuse(m.ToolUseID)
	case "api_retry":
		t.apiRetried(m)
	case "task_started", "task_updated", "task_notification", "background_tasks_changed":
		if m.Subtype == "task_notification" && !t.working {
			t.woken = true
		}
		t.taskMessage(m.Subtype, raw)
	}
}

// compacting records whether the agent compacts its conversation, from the first time it says so.
func (t *translator) compacting(is bool) {
	switch {
	case !is:
		t.compactingSince = time.Time{}
	case t.compactingSince.IsZero():
		t.compactingSince = t.now()
	}
}

// apiRetried shows on the activity that a call to the API failed and that the agent tries again;
// the first call of a turn may fail before anything else says the turn started.
func (t *translator) apiRetried(m *sdkMessage) {
	if m.Attempt <= 0 {
		return
	}
	t.beginTurn()
	kind := apiErrorKind(m.apiError(), m.ErrorStatus)
	t.retried = kind
	t.setPhase(hubloov1.ActivityPhase_ACTIVITY_PHASE_SENDING, "")
	retry := apiRetry{attempt: m.Attempt, maxRetries: max(m.MaxRetries, m.Attempt), kind: kind}
	if m.RetryDelayMs != nil && *m.RetryDelayMs >= 0 && *m.RetryDelayMs <= longestRetryWait.Milliseconds() {
		retry.at = t.now().Add(time.Duration(*m.RetryDelayMs) * time.Millisecond)
	}
	if m.ErrorStatus != nil && *m.ErrorStatus > 0 && *m.ErrorStatus <= math.MaxInt32 {
		retry.status = int32(*m.ErrorStatus)
	}
	if m.NoResponse != nil && m.NoResponse.WaitedMs > 0 && m.NoResponse.WaitedMs <= longestRetryWait.Milliseconds() {
		retry.noResponseAfter = time.Duration(m.NoResponse.WaitedMs) * time.Millisecond
	}
	t.activity.retry = retry
}

// apiFailed adds the notice of a failure of the API the turn ends on, in place of the text the
// agent wrote for it, when the app can say what failed in the language of the user; otherwise it
// reports false, and the text of the agent stays.
func (t *translator) apiFailed(name string, msg apiMessage) bool {
	kind := failureKind(name, msg, t.retried)
	if kind == hubloov1.ApiErrorKind_API_ERROR_KIND_UNSPECIFIED {
		return false
	}
	item := t.newItem("")
	item.Content = &hubloov1.Item_Notice{Notice: &hubloov1.Notice{
		Kind: hubloov1.NoticeKind_NOTICE_KIND_API_ERROR, ApiError: kind, Code: failureCode(name, kind),
	}}
	t.upsert(item)
	return true
}

// refuse marks a tool call the agent was not allowed to run.
func (t *translator) refuse(toolUseID string) {
	if toolUseID == "" {
		return
	}
	t.refused[toolUseID] = true
	if call := t.tools[toolUseID].GetToolCall(); call != nil && call.GetStatus() == hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING {
		call.Status = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_REFUSED
		t.upsert(t.tools[toolUseID])
	}
}

func (t *translator) assistant(m *sdkMessage) {
	t.stamp(m.stamps())
	t.beginTurn()
	t.withdraw(m.Supersedes)
	var msg apiMessage
	if json.Unmarshal(m.Message, &msg) != nil {
		return
	}
	if m.ParentToolUseID == "" && m.failed() && t.apiFailed(m.apiError(), msg) {
		return
	}
	if m.ParentToolUseID == "" {
		t.request(msg)
	}
	for _, block := range msg.blocks() {
		var item *hubloov1.Item
		switch block.Type {
		case "text":
			item = t.text(m.ParentToolUseID, msg.ID, block.Text)
		case "tool_use":
			item = t.toolUse(m.ParentToolUseID, block)
		}
		if item != nil && m.UUID != "" {
			t.byMessage[m.UUID] = append(t.byMessage[m.UUID], item)
		}
	}
}

// withdraw empties the items of the messages a new one replaces, as after a refusal fallback, so
// that the conversation does not show both attempts.
func (t *translator) withdraw(uuids []string) {
	for _, uuid := range uuids {
		for _, item := range t.byMessage[uuid] {
			if id := item.GetToolCall().GetToolUseId(); id != "" {
				t.toolDone(id)
			}
			item.Content = nil
			t.upsert(item)
		}
		delete(t.byMessage, uuid)
	}
}

// text completes the next text item streamed for the message, or adds one, and returns it.
func (t *translator) text(agent, messageID, text string) *hubloov1.Item {
	if pending := t.streamed[messageID]; messageID != "" && len(pending) > 0 {
		t.streamed[messageID] = pending[1:]
		shown := pending[0].GetAgentText().GetText() != ""
		if text == "" && !shown {
			return nil
		}
		pending[0].GetAgentText().Text = text
		t.upsert(pending[0])
		return pending[0]
	}
	if text == "" {
		return nil
	}
	item := t.newItem(agent)
	item.Content = &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: text}}
	t.upsert(item)
	return item
}

// toolUse adds the item of a tool call and returns it; none for a call already known or hidden.
// loadsHiddenTools tells whether a call only loads hidden tools: a tool search the agent makes to
// find the tools of hubloo before it calls them, which belongs to them. A search that requires the
// server of hubloo, such as "+hubloo card", finds none of the others.
func (t *translator) loadsHiddenTools(block contentBlock) bool {
	if block.Name != toolSearchTool {
		return false
	}
	var input struct {
		Query string `json:"query"`
	}
	if json.Unmarshal(block.Input, &input) != nil {
		return false
	}
	query := strings.TrimSpace(input.Query)
	names, ok := strings.CutPrefix(query, "select:")
	if !ok {
		return slices.ContainsFunc(strings.Fields(query), func(term string) bool {
			return strings.EqualFold(term, "+"+AgentToolsServer)
		})
	}
	for name := range strings.SplitSeq(names, ",") {
		if !t.hiddenTools[strings.TrimSpace(name)] {
			return false
		}
	}
	return true
}

func (t *translator) toolUse(agent string, block contentBlock) *hubloov1.Item {
	if block.ID == "" || t.tools[block.ID] != nil || t.hidden[block.ID] {
		return nil
	}
	if taskTools[block.Name] || t.hiddenTools[block.Name] || t.loadsHiddenTools(block) {
		t.hidden[block.ID] = true
		// The tasks of a sub-agent are its own business.
		if taskTools[block.Name] && agent == "" {
			t.taskUsed(block)
		}
		// A call that waits for the user may last hours: the agent runs a tool meanwhile, it never
		// stalls. The call stays hidden, its name with it.
		if t.waitingTools[block.Name] && agent == "" {
			t.running = append(t.running, block.ID)
			t.setPhase(hubloov1.ActivityPhase_ACTIVITY_PHASE_TOOL, "")
		}
		return nil
	}
	item := t.newItem(agent)
	if block.Name == planTool {
		item.Content = &hubloov1.Item_Plan{Plan: &hubloov1.Plan{Text: planText(block.Input)}}
	} else {
		input := cut(string(block.Input), maxInput)
		if input == "" {
			input = "{}"
		}
		call := &hubloov1.ToolCall{
			ToolUseId: block.ID, Name: block.Name, InputJson: input,
			Status: hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING,
		}
		if t.refused[block.ID] {
			call.Status = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_REFUSED
		} else if !t.awaitsUser(block.ID) {
			call.StartTime = timestamppb.New(t.now())
		}
		if change, ok := changeFromInput(block.Name, block.Input); ok {
			setChange(call, change)
		}
		item.Content = &hubloov1.Item_ToolCall{ToolCall: call}
	}
	t.tools[block.ID] = item
	t.upsert(item)
	if agent == "" {
		t.running = append(t.running, block.ID)
		t.setPhase(hubloov1.ActivityPhase_ACTIVITY_PHASE_TOOL, block.Name)
	}
	return item
}

func setChange(call *hubloov1.ToolCall, change fileChange) {
	call.FilePath, call.LinesAdded, call.LinesRemoved, call.Diff = change.path, change.added, change.removed, change.diff
}

// staged tells whether the result of an edit or a write says it was held for review rather than
// written.
func staged(structured json.RawMessage) bool {
	var result struct {
		Staged bool `json:"staged"`
	}
	return json.Unmarshal(structured, &result) == nil && result.Staged
}

// agentTools are the tools through which the agent starts a sub-agent.
var agentTools = map[string]bool{"Agent": true, "Task": true}

// launchedAgent returns the agent a call of tool started in the background, as its result says;
// empty when the call started none there. A workflow launched answers alike, but the block of the
// background follows it.
func launchedAgent(tool string, structured json.RawMessage) string {
	var result struct {
		Status  string `json:"status"`
		AgentID string `json:"agentId"`
	}
	if !agentTools[tool] || json.Unmarshal(structured, &result) != nil || result.Status != "async_launched" {
		return ""
	}
	return result.AgentID
}

// detached tells whether the result of a call says the call goes on in the background.
func detached(structured json.RawMessage) bool {
	var result struct {
		DetachedToolCall bool `json:"detachedToolCall"`
	}
	return json.Unmarshal(structured, &result) == nil && result.DetachedToolCall
}

// planText reads the plan from the input or the result of ExitPlanMode.
func planText(raw json.RawMessage) string {
	var in struct {
		Plan string `json:"plan"`
	}
	_ = json.Unmarshal(raw, &in)
	return in.Plan
}

func (t *translator) user(m *sdkMessage) {
	var msg apiMessage
	if json.Unmarshal(m.Message, &msg) != nil {
		return
	}
	if m.ParentToolUseID == "" && (m.IsCompactSummary || t.compaction != nil) {
		if summary, ok := compactSummary(msg); ok {
			t.summarize(summary)
			return
		}
	}
	for _, block := range msg.blocks() {
		if block.Type == "tool_result" {
			t.toolResult(m.ParentToolUseID, block, m.ToolUseResult)
		}
	}
}

// compacted adds the notice of a compaction of the conversation: the items before it stay, the
// agent reads its summary in their place from now on.
func (t *translator) compacted() {
	item := t.newItem("")
	item.Content = &hubloov1.Item_Notice{Notice: &hubloov1.Notice{
		Kind: hubloov1.NoticeKind_NOTICE_KIND_COMPACTED, Idle: t.idle != "",
	}}
	t.compaction = item
	t.upsert(item)
}

// summarize completes the notice of the last compaction with the summary the agent wrote; a
// summary that comes without the boundary before it, as in an older history, adds its own notice.
func (t *translator) summarize(summary string) {
	if t.compaction == nil {
		t.compacted()
	}
	t.compaction.GetNotice().Summary = summary
	t.upsert(t.compaction)
	t.compaction = nil
}

// compactPreamble opens the message through which Claude Code hands the agent the summary of the
// conversation it compacted.
const compactPreamble = "This session is being continued from a previous conversation"

// compactSummary returns the summary a message of the user carries after a compaction, without the
// sentences and the context Claude Code wraps it in; false for any other message.
func compactSummary(msg apiMessage) (string, bool) {
	var text string
	if json.Unmarshal(msg.Content, &text) != nil {
		var parts []string
		for _, block := range msg.blocks() {
			if block.Type == "text" {
				parts = append(parts, block.Text)
			}
		}
		text = strings.Join(parts, "\n")
	}
	text = strings.TrimSpace(text)
	if !strings.HasPrefix(text, compactPreamble) {
		return "", false
	}
	text = withoutReminders(text)
	if _, after, ok := strings.Cut(text, "Summary:"); ok {
		text = after
	} else if _, after, ok := strings.Cut(text, "\n\n"); ok {
		text = after
	} else {
		text = ""
	}
	for _, marker := range compactTrailers {
		if before, _, ok := strings.Cut(text, marker); ok {
			text = before
		}
	}
	return strings.TrimSpace(text), true
}

// compactTrailers open the sentences Claude Code adds after the summary, meant for the agent: where
// the full transcript lies, how to resume, what the kept messages are. The summary ends at the
// first of them.
var compactTrailers = []string{
	"\n\nIf you need specific details from before compaction",
	"Continue the conversation from where it left off",
	"The messages after this summary",
}

// withoutReminders takes the system reminders out of a text, which are context for the agent.
func withoutReminders(text string) string {
	const open, closing = "<system-reminder>", "</system-reminder>"
	for {
		start := strings.Index(text, open)
		if start < 0 {
			return text
		}
		end := strings.Index(text[start:], closing)
		if end < 0 {
			return text[:start]
		}
		text = text[:start] + text[start+end+len(closing):]
	}
}

// toolResult completes the tool call it answers with its output; structured is what the tool
// returned to the SDK, richer than the text the model reads.
func (t *translator) toolResult(agent string, block contentBlock, structured json.RawMessage) {
	if call, ok := t.taskCalls[block.ToolUseID]; ok {
		delete(t.taskCalls, block.ToolUseID)
		t.taskDone(call, block.IsError, structured)
		return
	}
	item := t.tools[block.ToolUseID]
	if item == nil {
		// A hidden call that waits for the user ran until now.
		if agent == "" {
			t.toolDone(block.ToolUseID)
		}
		return
	}
	switch content := item.GetContent().(type) {
	case *hubloov1.Item_Plan:
		if plan := planText(structured); plan != "" && plan != content.Plan.GetText() {
			content.Plan.Text = plan
			t.upsert(item)
		}
	case *hubloov1.Item_ToolCall:
		if detached(structured) {
			// The call stepped aside for a message of the user and still runs; its result comes
			// in a later turn.
			break
		}
		call := content.ToolCall
		output := toolOutput(block.Content)
		call.Output = cut(output, maxOutput)
		failed := block.IsError && !alreadyRead(call.GetName(), output)
		launched := launchedAgent(call.GetName(), structured)
		switch {
		// A denial the agent reports is advisory: a call that answers without an error ran.
		case failed && t.refused[block.ToolUseID]:
			call.Status = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_REFUSED
		case failed:
			call.Status = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED
		case launched != "":
			// The result only says the sub-agent started: the call runs until a message about the
			// task of its agent says it ended.
			t.launched[launched] = block.ToolUseID
		default:
			call.Status = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED
			switch {
			case !fileTools[call.GetName()]:
			case staged(structured):
				// Held for review, the file is unchanged: nothing was applied to show.
				call.LinesAdded, call.LinesRemoved, call.Diff = 0, 0, ""
			default:
				if change, ok := changeFromResult(structured); ok {
					setChange(call, change)
				}
			}
		}
		t.upsert(item)
	}
	if agent != "" {
		return
	}
	t.toolDone(block.ToolUseID)
}

// toolDone takes a call of the agent out of those that run, and shows what it still waits for.
func (t *translator) toolDone(toolUseID string) {
	before := len(t.running)
	t.running = slices.DeleteFunc(t.running, func(id string) bool { return id == toolUseID })
	if !t.working || len(t.running) == before {
		return
	}
	if len(t.running) > 0 {
		t.setPhase(hubloov1.ActivityPhase_ACTIVITY_PHASE_TOOL, t.tools[t.running[len(t.running)-1]].GetToolCall().GetName())
		return
	}
	t.setPhase(hubloov1.ActivityPhase_ACTIVITY_PHASE_SENDING, "")
}

func (t *translator) streamEvent(m *sdkMessage) {
	t.stamp(m.stamps())
	t.beginTurn()
	var ev streamEvent
	if json.Unmarshal(m.Event, &ev) != nil {
		return
	}
	agent := m.ParentToolUseID
	main := agent == ""
	s := t.streams[agent]
	if s == nil {
		s = &stream{texts: map[int]*hubloov1.Item{}}
		t.streams[agent] = s
	}
	switch ev.Type {
	case "message_start":
		s.messageID, s.texts = ev.Message.ID, map[int]*hubloov1.Item{}
		if main {
			t.activity.inputTokens += ev.Message.Usage.input()
			t.messageOutput, t.startOutput, t.thinkingEstimate, t.streamedChars = 0, ev.Message.Usage.OutputTokens, 0, 0
			t.estimateOutput()
			if ev.Message.Usage.input() > 0 {
				t.cached(ev.Message.ID, ev.Message.Usage)
			}
		}
	case "content_block_start":
		switch ev.ContentBlock.Type {
		case "text":
			item := t.newItem(agent)
			item.Content = &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{}}
			s.texts[ev.Index] = item
			if s.messageID != "" {
				t.streamed[s.messageID] = append(t.streamed[s.messageID], item)
			}
			t.setMainPhase(main, hubloov1.ActivityPhase_ACTIVITY_PHASE_RECEIVING)
		case "thinking", "redacted_thinking":
			t.setMainPhase(main, hubloov1.ActivityPhase_ACTIVITY_PHASE_THINKING)
		case "tool_use":
			t.setMainPhase(main, hubloov1.ActivityPhase_ACTIVITY_PHASE_RECEIVING)
		}
	case "content_block_delta":
		switch ev.Delta.Type {
		case "text_delta":
			item := s.texts[ev.Index]
			if item == nil || ev.Delta.Text == "" {
				return
			}
			// The item shows with its first text, so that a block cut before any never shows.
			if item.GetAgentText().GetText() == "" {
				t.upsert(item)
			}
			item.GetAgentText().Text += ev.Delta.Text
			t.out = append(t.out, executor.Live{Event: &hubloov1.LiveEvent{
				SessionId: t.sessionID,
				Change: &hubloov1.LiveEvent_TextDelta{TextDelta: &hubloov1.TextDelta{
					ItemId: item.GetId(), Text: ev.Delta.Text,
				}},
			}})
			t.setMainPhase(main, hubloov1.ActivityPhase_ACTIVITY_PHASE_RECEIVING)
			t.countStreamed(main, ev.Delta.Text)
		case "input_json_delta":
			t.countStreamed(main, ev.Delta.PartialJSON)
		case "thinking_delta":
			t.setMainPhase(main, hubloov1.ActivityPhase_ACTIVITY_PHASE_THINKING)
		}
	case "message_delta":
		if main && ev.Usage.OutputTokens > 0 {
			// The usage the API counted replaces the estimate made as the text came, and goes out
			// at once: no other token of the message follows.
			t.messageOutput, t.sentAt = ev.Usage.OutputTokens, time.Time{}
		}
	case "message_stop":
		if main {
			t.activity.outputTokens += t.messageOutput
			t.messageOutput = 0
		}
	}
}

// charsPerToken is about how many characters a token of text holds, for the estimate of the tokens
// of a message the API has not counted yet.
const charsPerToken = 4

// countStreamed counts what the main agent streamed of its message, its text or the input of a tool: the
// usage of the message comes only once it ends, and until then the tokens received grow with it.
func (t *translator) countStreamed(main bool, text string) {
	if !main {
		return
	}
	t.streamedChars += int64(utf8.RuneCountInString(text))
	t.estimateOutput()
}

// estimateOutput estimates the output of the message streaming: the estimate of its thinking, then
// a token for every charsPerToken characters streamed. It never goes down while the message streams.
func (t *translator) estimateOutput() {
	t.messageOutput = max(t.messageOutput, t.startOutput, t.thinkingEstimate+t.streamedChars/charsPerToken)
}

// request records a call of the agent itself: what it read and wrote is the context it fills. A
// call without usage, as the synthetic messages of the agent, says nothing of the context.
func (t *translator) request(msg apiMessage) {
	input := msg.Usage.input()
	if input == 0 {
		return
	}
	t.contextTokens = input + msg.Usage.OutputTokens
	if msg.Model != "" {
		t.contextModel = msg.Model
	}
	t.cached(msg.ID, msg.Usage)
}

// cached records a call of the agent itself as the API begins to answer it, or answers it: the
// cache of what the call read lives on from its first word, for as long as the call asked of what
// it wrote, or the last call that wrote asked.
func (t *translator) cached(messageID string, usage sdkUsage) {
	if messageID == "" || messageID != t.cache.messageID {
		t.cache = modelCache{messageID: messageID, at: t.now().Round(0), ttl: t.cache.ttl}
	}
	if ttl := usage.cacheTTL(); ttl > 0 {
		t.cache.ttl = ttl
	}
}

// cacheLost records that what the last call of the agent left in the cache of the model no longer
// serves the conversation, as once the user rewound it or changed its model: there is nothing to
// keep warm until the next call.
func (t *translator) cacheLost() {
	t.cache.spent = true
}

// contextWindow is the context window of the agent, as the result reports it: that of the model of
// its last call, else of the model of the session, else the largest of the models the turn used.
func (t *translator) contextWindow(models map[string]sdkModelUsage) int64 {
	for _, model := range []string{t.contextModel, t.model} {
		if u, ok := models[model]; ok && model != "" && u.ContextWindow > 0 {
			return u.ContextWindow
		}
	}
	var window int64
	for _, m := range models {
		window = max(window, m.ContextWindow)
	}
	return window
}

func (t *translator) setMainPhase(main bool, phase hubloov1.ActivityPhase) {
	if main {
		t.setPhase(phase, "")
	}
}

// ownTurn tells whether a result ends a turn the agent ran on its own while a message of the user
// waits for its own turn: a turn no message of the user opened, as when an agent resumed tells its
// model that a background task of the agent before it stopped, and that names none of them.
func (t *translator) ownTurn(m *sdkMessage) bool {
	kind := m.originKind()
	if kind == "" || kind == "human" || len(m.stamps()) > 0 {
		return false
	}
	return t.opener != "" || len(t.queued) > 0 || len(t.unacked) > 0
}

// ownTurnEnded records the end of a turn the agent ran on its own while a message of the user
// waits: the turn of the message is still to come, so the turn under way goes on and no message is
// taken. A turn that called the model shows what it used; one that did not shows nothing.
func (t *translator) ownTurnEnded(m *sdkMessage) {
	if m.NumTurns == 0 {
		return
	}
	t.finishStreamed()
	t.turnEnded(m)
}

// turnEnded adds the item of the end of the turn a result ends, with what it used.
func (t *translator) turnEnded(m *sdkMessage) {
	item := t.newItem("")
	item.Content = &hubloov1.Item_TurnEnded{TurnEnded: &hubloov1.TurnEnded{
		InputTokens:      m.Usage.InputTokens,
		OutputTokens:     m.Usage.OutputTokens,
		CacheReadTokens:  m.Usage.CacheReadInputTokens,
		CacheWriteTokens: m.Usage.CacheCreationInputTokens,
		DurationMs:       int64(m.DurationMS),
		Error:            m.IsError,
		ContextTokens:    t.contextTokens,
		ContextWindow:    t.contextWindow(m.ModelUsage),
	}}
	t.upsert(item)
	t.reportUsage(m.ModelUsage)
}

func (t *translator) result(m *sdkMessage) {
	// A message folded into the turn may be stamped on the result only.
	t.stamp(m.stamps())
	// The turn took every message out of the queue, as one interrupted before it answered did,
	// whatever it stamped.
	t.acknowledge(t.unacknowledged())
	t.finishStreamed()
	// A compaction made unseen while the agent was idle ends unseen: the session waits as it did,
	// with nothing new for the user to read but the notice of the compaction.
	if !t.quiet {
		t.turnEnded(m)
		t.out = append(t.out, executor.TurnEnded{Error: m.IsError})
	}
	// A failure to start is the only one the agent cannot recover from by itself.
	t.endTurn(m.StartupFailureReason != "")
}

// reportUsage reports how much of its context window the agent fills, when it changed.
func (t *translator) reportUsage(models map[string]sdkModelUsage) {
	if t.contextTokens == 0 {
		return
	}
	usage := executor.Usage{ContextTokens: t.contextTokens, ContextWindow: t.contextWindow(models)}
	if usage == t.usage {
		return
	}
	t.usage = usage
	t.out = append(t.out, usage)
}

// limitOrder places the limits the agent knows, the shortest first; the others follow by kind.
var limitOrder = []string{"five_hour", "seven_day", "seven_day_opus", "seven_day_sonnet", "seven_day_overage_included", "overage"}

// rateLimit records the limits of the subscription an event reports, and reports every limit when
// one changed. A window the agent sends without its kind or its use says nothing to show; the
// status of the event qualifies its own kind only.
func (t *translator) rateLimit(info *sdkRateLimit) {
	if info == nil {
		return
	}
	windows := maps.Clone(info.UnifiedWindows)
	if windows == nil {
		windows = map[string]sdkRateWindow{}
	}
	if info.RateLimitType != "" {
		if info.Utilization != nil {
			windows[info.RateLimitType] = sdkRateWindow{Utilization: info.Utilization, ResetsAt: info.ResetsAt}
		} else if _, ok := windows[info.RateLimitType]; !ok && info.Status == "rejected" {
			// A limit that refuses the agent is spent, whether or not the agent says its use.
			full := 1.0
			windows[info.RateLimitType] = sdkRateWindow{Utilization: &full, ResetsAt: info.ResetsAt}
		}
	}
	changed := false
	for kind, w := range windows {
		if kind == "" || w.Utilization == nil {
			continue
		}
		limit := executor.Limit{Kind: kind, Fraction: min(max(*w.Utilization, 0), 1), Reset: resetTime(w.ResetsAt)}
		switch previous := t.limits[kind]; {
		case kind == info.RateLimitType:
			limit.Status = limitStatuses[info.Status]
		case previous.Reset.Equal(limit.Reset):
			// The status the agent gave a window holds until the window resets.
			limit.Status = previous.Status
		}
		if t.limits[kind] != limit {
			t.limits[kind] = limit
			changed = true
		}
	}
	if !changed {
		return
	}
	limits := slices.Collect(maps.Values(t.limits))
	slices.SortFunc(limits, func(a, b executor.Limit) int {
		return cmp.Or(cmp.Compare(rankOf(a.Kind), rankOf(b.Kind)), cmp.Compare(a.Kind, b.Kind))
	})
	t.out = append(t.out, executor.Limits{Limits: limits})
}

// resetTime reads when a window resets, sent in seconds since the epoch, or in milliseconds by an
// agent that would send them so; zero when unknown. A fraction rounds to the nearest second, so a
// reset sent a hair before the hour stays on the hour.
func resetTime(at float64) time.Time {
	switch {
	case at <= 0:
		return time.Time{}
	case at > 1e12:
		return time.UnixMilli(int64(math.Round(at))).Round(time.Second).UTC()
	default:
		return time.Unix(int64(math.Round(at)), 0).UTC()
	}
}

// limitStatuses are the statuses of a limit as the agent names them.
var limitStatuses = map[string]executor.LimitStatus{
	"allowed":         executor.LimitAllowed,
	"allowed_warning": executor.LimitWarning,
	"rejected":        executor.LimitReached,
}

// rankOf is the place of a kind of limit in limitOrder, after them all when unknown.
func rankOf(kind string) int {
	if i := slices.Index(limitOrder, kind); i >= 0 {
		return i
	}
	return len(limitOrder)
}

// beginTurn starts a turn when the agent starts working. An agent that does not stamp the
// messages it takes takes the first waiting in the queue: the runner gives it one per turn.
func (t *translator) beginTurn() {
	if t.working {
		return
	}
	t.working, t.woken = true, false
	t.lastFrame = t.now()
	t.activity = activity{phase: hubloov1.ActivityPhase_ACTIVITY_PHASE_SENDING, since: t.now()}
	t.messageOutput, t.startOutput, t.thinkingEstimate, t.streamedChars = 0, 0, 0, 0
	t.retried = hubloov1.ApiErrorKind_API_ERROR_KIND_UNSPECIFIED
	if !t.stamps && len(t.queued) > 0 {
		t.take(t.queued[:1:1])
	}
	if len(t.permissions) == 0 && !t.quiet {
		t.setState(hubloov1.SessionState_SESSION_STATE_WORKING)
	}
}

// dropPermissions resolves the permission requests left unanswered: the agent no longer waits for
// them once its turn or its run is over.
func (t *translator) dropPermissions() {
	ids := make([]string, 0, len(t.permissions))
	for id := range t.permissions {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	// Nobody refused them: like a cancelled request, the call is not marked as refused by the user.
	for _, id := range ids {
		t.out = append(t.out, executor.PermissionResolved{Request: t.permissions[id].request, Allowed: false})
	}
	clear(t.permissions)
}

// endCalls fails the calls still running when the run ends: no result will ever come for them.
func (t *translator) endCalls() {
	ids := make([]string, 0, len(t.tools))
	for id, item := range t.tools {
		if item.GetToolCall().GetStatus() == hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING {
			ids = append(ids, id)
		}
	}
	slices.Sort(ids)
	for _, id := range ids {
		t.tools[id].GetToolCall().Status = hubloov1.ToolCallStatus_TOOL_CALL_STATUS_FAILED
		t.upsert(t.tools[id])
	}
	t.running = nil
}

func (t *translator) endTurn(failed bool) {
	t.idle, t.quiet = "", false
	t.compacting(false)
	t.turnTook = nil
	t.dropPermissions()
	t.working = false
	t.running = nil
	t.streams = map[string]*stream{}
	t.activity.phase, t.activity.tool, t.activity.retry = hubloov1.ActivityPhase_ACTIVITY_PHASE_IDLE, "", apiRetry{}
	switch {
	case failed:
		t.setState(hubloov1.SessionState_SESSION_STATE_FAILED)
	default:
		t.setState(hubloov1.SessionState_SESSION_STATE_WAITING)
	}
}

// lifecycle follows a message of the queue of the agent: one it takes into a turn, its own or the
// one under way in between two steps, leaves the queue then, before the agent answers it.
func (t *translator) lifecycle(m *sdkMessage) {
	switch m.State {
	case "started":
		t.opener = ""
		t.turnTook = append(t.turnTook, m.CommandUUID)
		t.take([]string{m.CommandUUID})
	case "queued":
		t.putBack(m.CommandUUID)
	}
}

// putBack follows a message the agent took into the turn under way, after the one that opened it,
// and put back in its queue, as a stop crossed it: it waits again, ahead of the others but those
// sent now, until it runs in a turn of its own, so that the session does not wait for the user
// meanwhile. A message the agent says it queued as it first gets it stays as it is.
func (t *translator) putBack(key string) {
	item, ok := t.users[key]
	if !ok || slices.Index(t.turnTook, key) <= 0 || !slices.Contains(t.unacked, key) {
		return
	}
	t.turnTook = slices.DeleteFunc(t.turnTook, func(k string) bool { return k == key })
	t.queued = slices.Insert(t.queued, t.queuedNow, key)
	item.GetUserMessage().Queued = true
	t.upsert(item)
}

// stamp takes the messages the agent says it took; once it has said so, only its stamps take
// messages out of the queue. An agent that does not stamp has taken the messages out of the queue
// once it answers: it took them in the turn it answers in. Either way a message is said taken only
// once the agent answers, while the agent wrote it in its conversation before: a run that ends in
// between leaves it marked as not taken, and the next agent is given it again.
func (t *translator) stamp(clientMessageIDs []string) {
	if len(clientMessageIDs) == 0 {
		if !t.stamps {
			t.acknowledge(t.unacknowledged())
		}
		return
	}
	t.stamps = true
	t.acknowledge(clientMessageIDs)
	t.take(clientMessageIDs)
}

// acknowledge records that the agent took the messages of the user under keys, out of the queue
// or not: it kept them in its conversation, and an agent started after it is not given them again.
// A message still queued says so as it leaves the queue.
func (t *translator) acknowledge(keys []string) {
	var taken []string
	for _, key := range keys {
		index := slices.Index(t.unacked, key)
		if index < 0 {
			continue
		}
		t.unacked = slices.Delete(t.unacked, index, index+1)
		item := t.users[key]
		item.GetUserMessage().Unacknowledged = false
		if !slices.Contains(t.queued, key) {
			taken = append(taken, item.GetId())
		}
	}
	if len(taken) > 0 {
		t.out = append(t.out, executor.Taken{ItemIDs: taken})
	}
}

// unacknowledged returns the keys of the messages of the user out of the queue the agent has not
// said it took.
func (t *translator) unacknowledged() []string {
	if len(t.unacked) == 0 {
		return nil
	}
	return slices.DeleteFunc(slices.Clone(t.unacked), func(key string) bool { return slices.Contains(t.queued, key) })
}

// take marks the messages of the user the agent took out of the queue.
func (t *translator) take(clientMessageIDs []string) {
	for _, key := range clientMessageIDs {
		index := slices.Index(t.queued, key)
		if index < 0 {
			continue
		}
		t.queued = slices.Delete(t.queued, index, index+1)
		if index < t.queuedNow {
			t.queuedNow--
		}
		item := t.users[key]
		item.GetUserMessage().Queued = false
		t.upsert(item)
	}
}

// finishStreamed completes the text items whose message never came, as when the agent was
// interrupted while it wrote.
func (t *translator) finishStreamed() {
	ids := make([]string, 0, len(t.streamed))
	for id := range t.streamed {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	for _, id := range ids {
		for _, item := range t.streamed[id] {
			if item.GetAgentText().GetText() != "" {
				t.upsert(item)
			}
		}
	}
	t.streamed = map[string][]*hubloov1.Item{}
}

func (t *translator) setState(state hubloov1.SessionState) {
	if t.state == state {
		return
	}
	t.state = state
	t.out = append(t.out, executor.StateChanged{State: state})
}

func (t *translator) setPhase(phase hubloov1.ActivityPhase, tool string) {
	t.activity.phase, t.activity.tool = phase, tool
}

func (t *translator) newItem(agent string) *hubloov1.Item {
	return &hubloov1.Item{
		Id: t.newID(), SessionId: t.sessionID, CreateTime: timestamppb.New(t.now()), AgentId: agent,
	}
}

func (t *translator) upsert(item *hubloov1.Item) {
	t.out = append(t.out, executor.ItemUpserted{Item: proto.CloneOf(item)})
}

// activityTokenInterval is how long a change of the tokens of the activity alone waits after the
// activity last went out: the tokens grow with every delta, which would double the frames of the
// stream, while a reader sees a few changes a second.
const activityTokenInterval = 150 * time.Millisecond

// current is the activity as it shows now.
func (t *translator) current() activity {
	current := t.activity
	current.outputTokens += t.messageOutput
	// An agent may say it compacts before its turn begins: only a turn shows it.
	if t.working {
		current.compactingSince = t.compactingSince
	}
	return current
}

// tokensWait tells whether the activity changed in its tokens alone, too soon after it last went
// out.
func (t *translator) tokensWait(current activity) bool {
	tokensOnly := current
	tokensOnly.inputTokens, tokensOnly.outputTokens = t.sent.inputTokens, t.sent.outputTokens
	return tokensOnly == t.sent && t.now().Sub(t.sentAt) < activityTokenInterval
}

// flush returns the updates of the last call, closed by the activity when it changed.
func (t *translator) flush() []executor.Update {
	if current := t.current(); current != t.sent && !t.tokensWait(current) {
		t.sent, t.sentAt = current, t.now()
		t.out = append(t.out, executor.Live{Event: &hubloov1.LiveEvent{
			SessionId: t.sessionID,
			Change:    &hubloov1.LiveEvent_Activity{Activity: current.proto()},
		}})
	}
	out := t.out
	t.out = nil
	return out
}

// proto is the activity as the live event says it.
func (a activity) proto() *hubloov1.Activity {
	said := &hubloov1.Activity{
		Phase:        a.phase,
		Since:        timestamppb.New(a.since),
		InputTokens:  a.inputTokens,
		OutputTokens: a.outputTokens,
		Tool:         a.tool,
		Retry:        a.retry.proto(),
	}
	if !a.compactingSince.IsZero() {
		said.CompactingSince = timestamppb.New(a.compactingSince)
	}
	return said
}

// proto is the retry as the activity says it, nil when none.
func (r apiRetry) proto() *hubloov1.ApiRetry {
	if r.attempt == 0 {
		return nil
	}
	retry := &hubloov1.ApiRetry{Attempt: r.attempt, MaxRetries: r.maxRetries, Kind: r.kind, HttpStatus: r.status}
	if !r.at.IsZero() {
		retry.RetryTime = timestamppb.New(r.at)
	}
	if r.noResponseAfter > 0 {
		retry.NoResponseAfter = durationpb.New(r.noResponseAfter)
	}
	return retry
}
