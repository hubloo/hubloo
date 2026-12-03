package claudecode

import (
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// A call starts to run when the agent calls it, unless it asks the user first: it then starts when
// the user allows it, and has no start while it waits. A call that waits for its turn behind
// another starts later than it was made: the time the agent says it has run, in whole seconds,
// corrects its start once it tells it. The app counts how long a call has run from its start.

// awaitsUser tells whether a permission request of the call waits for the user.
func (t *translator) awaitsUser(toolUseID string) bool {
	for _, p := range t.permissions {
		if p.toolUseID == toolUseID {
			return true
		}
	}
	return false
}

// startAt sets the start of a running call, or unsets it at nil, and sends the call again when
// that changes it.
func (t *translator) startAt(toolUseID string, start *time.Time) {
	item := t.tools[toolUseID]
	call := item.GetToolCall()
	if call.GetStatus() != hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING {
		return
	}
	switch {
	case start != nil:
		call.StartTime = timestamppb.New(*start)
	case call.GetStartTime() != nil:
		call.StartTime = nil
	default:
		return
	}
	t.upsert(item)
}

// progressed reads how long a running call has run, as the agent tells it. A start within a second
// of the one known stays, since the agent counts whole seconds: the call goes out again only when it
// started later or earlier than known, once.
func (t *translator) progressed(m *sdkMessage) {
	call := t.tools[m.ToolUseID].GetToolCall()
	// The retry of a sub-agent says it has run for no time at all, whatever the time its call ran.
	if call.GetStatus() != hubloov1.ToolCallStatus_TOOL_CALL_STATUS_RUNNING || m.ElapsedTimeSeconds <= 0 ||
		m.SubagentType != "" || t.awaitsUser(m.ToolUseID) {
		return
	}
	start := t.now().Add(-time.Duration(m.ElapsedTimeSeconds * float64(time.Second)))
	if known := call.GetStartTime(); known != nil && known.AsTime().Sub(start).Abs() < time.Second {
		return
	}
	t.startAt(m.ToolUseID, &start)
}
