package claudecode

import (
	"encoding/json"
	"time"
)

// sdkMessage holds the fields the translator reads from any message of the Claude Agent SDK; the
// others are left out, so a field the SDK adds changes nothing.
type sdkMessage struct {
	Type             string          `json:"type"`
	Subtype          string          `json:"subtype"`
	SessionID        string          `json:"session_id"`
	UUID             string          `json:"uuid"`
	Supersedes       []string        `json:"supersedes"`
	ParentToolUseID  string          `json:"parent_tool_use_id"`
	UserMessageUUID  string          `json:"user_message_uuid"`
	UserMessageUUIDs []string        `json:"user_message_uuids"`
	Message          json.RawMessage `json:"message"`
	Event            json.RawMessage `json:"event"`
	ToolUseResult    json.RawMessage `json:"tool_use_result"`
	// IsCompactSummary marks the message of the user that hands the agent the summary of the
	// conversation it compacted.
	IsCompactSummary bool `json:"isCompactSummary"`

	// system init
	Model string `json:"model"`
	// Cwd is the folder the agent works in, in the init message.
	Cwd string `json:"cwd"`

	// result
	IsError bool `json:"is_error"`
	// NumTurns counts the calls of the model in the turn a result ends.
	NumTurns int `json:"num_turns"`
	// Origin says who opened the turn a result ends, read only by originKind: another message may
	// give the name another shape.
	Origin               json.RawMessage          `json:"origin"`
	DurationMS           float64                  `json:"duration_ms"`
	Usage                sdkUsage                 `json:"usage"`
	ModelUsage           map[string]sdkModelUsage `json:"modelUsage"`
	StartupFailureReason string                   `json:"startup_failure_reason"`

	// rate_limit_event
	RateLimitInfo *sdkRateLimit `json:"rate_limit_info"`

	// system session_state_changed, command_lifecycle
	State string `json:"state"`
	// command_lifecycle: the message of the queue of the agent whose state changes, by the
	// identifier it was given with.
	CommandUUID string `json:"command_uuid"`
	// system status
	Status string `json:"status"`
	// system thinking_tokens
	EstimatedTokens int64 `json:"estimated_tokens"`
	// system permission_denied, tool_progress
	ToolName  string `json:"tool_name"`
	ToolUseID string `json:"tool_use_id"`
	// tool_progress: how long the call has run, in whole seconds, and the type of the sub-agent a
	// retry of a sub-agent names.
	ElapsedTimeSeconds float64 `json:"elapsed_time_seconds"`
	SubagentType       string  `json:"subagent_type"`

	// Error is what failed, on an assistant message the agent wrote for a failure of the API and on
	// system api_retry. Raw, since another message may carry an error of another shape.
	Error json.RawMessage `json:"error"`
	// system api_retry
	Attempt    int32 `json:"attempt"`
	MaxRetries int32 `json:"max_retries"`
	// ErrorStatus is the HTTP status of the failed call, null when no response came.
	ErrorStatus *int `json:"error_status"`
	// RetryDelayMs is how long the agent waits before it retries, nil when it does not say.
	RetryDelayMs *int64 `json:"retry_delay_ms"`
	// NoResponse is set when the failed call gave up on an API that sent nothing back in time.
	NoResponse *noResponse `json:"no_response"`
}

// noResponse is how long a call to the API waited for the API to start answering before it gave up.
type noResponse struct {
	WaitedMs int64 `json:"waited_ms"`
}

// originKind is the kind of what opened the turn a result ends: human for the user, or another,
// such as task-notification for a turn the agent ran on its own once a background task ended;
// empty when the agent does not say.
func (m *sdkMessage) originKind() string {
	var origin struct {
		Kind string `json:"kind"`
	}
	_ = json.Unmarshal(m.Origin, &origin)
	return origin.Kind
}

// failed tells whether an assistant message is the one the agent wrote for a failure of the API.
func (m *sdkMessage) failed() bool {
	name := m.apiError()
	return m.Type == "assistant" && name != "" && name != notAPIFailure
}

// apiError is the failure of the API a message names, empty when none or not a name.
func (m *sdkMessage) apiError() string {
	var name string
	if json.Unmarshal(m.Error, &name) != nil {
		return ""
	}
	return name
}

// stamps are the client identifiers of the messages of the user the agent has taken.
func (m *sdkMessage) stamps() []string {
	if len(m.UserMessageUUIDs) > 0 {
		return m.UserMessageUUIDs
	}
	if m.UserMessageUUID != "" {
		return []string{m.UserMessageUUID}
	}
	return nil
}

// sdkUsage is the usage of the Messages API.
type sdkUsage struct {
	InputTokens              int64 `json:"input_tokens"`
	OutputTokens             int64 `json:"output_tokens"`
	CacheReadInputTokens     int64 `json:"cache_read_input_tokens"`
	CacheCreationInputTokens int64 `json:"cache_creation_input_tokens"`
	// CacheCreation splits the tokens written to the cache by how long they live there.
	CacheCreation struct {
		FiveMinutes int64 `json:"ephemeral_5m_input_tokens"`
		OneHour     int64 `json:"ephemeral_1h_input_tokens"`
	} `json:"cache_creation"`
}

// input is every token the model read, from the cache or not.
func (u sdkUsage) input() int64 {
	return u.InputTokens + u.CacheReadInputTokens + u.CacheCreationInputTokens
}

// cacheTTL is how long what a call wrote to the cache lives there without another call: the
// shortest of what it wrote, which Claude Code asks for five minutes or an hour; zero when it
// wrote nothing.
func (u sdkUsage) cacheTTL() time.Duration {
	switch {
	case u.CacheCreation.FiveMinutes > 0:
		return 5 * time.Minute
	case u.CacheCreation.OneHour > 0:
		return time.Hour
	}
	return 0
}

// sdkModelUsage is what a model of the agent used in a turn.
type sdkModelUsage struct {
	ContextWindow int64 `json:"contextWindow"`
}

// sdkRateLimit is a limit of the subscription of the user, which the agent reports as it changes.
// Claude Code sends the use of each window in unifiedWindows, which the typings of the SDK leave
// out, and the top-level utilization only for some of them.
type sdkRateLimit struct {
	// Status is allowed, allowed_warning or rejected, for the limit of RateLimitType.
	Status        string `json:"status"`
	RateLimitType string `json:"rateLimitType"`
	// Utilization is the share of the limit used, from 0 to 1.
	Utilization *float64 `json:"utilization"`
	// ResetsAt is when the limit resets, in seconds since the epoch.
	ResetsAt float64 `json:"resetsAt"`
	// UnifiedWindows holds the windows the agent knows the use of, by kind.
	UnifiedWindows map[string]sdkRateWindow `json:"unifiedWindows"`
}

// sdkRateWindow is the use of one window of the subscription.
type sdkRateWindow struct {
	// Utilization is the share of the window used, from 0 to 1.
	Utilization *float64 `json:"utilization"`
	// ResetsAt is when the window resets, in seconds since the epoch.
	ResetsAt float64 `json:"resetsAt"`
}

// apiMessage is the message of an assistant or a user message: a BetaMessage or a MessageParam,
// whose content is a string or a list of blocks.
type apiMessage struct {
	ID      string          `json:"id"`
	Model   string          `json:"model"`
	Content json.RawMessage `json:"content"`
	Usage   sdkUsage        `json:"usage"`
}

// blocks returns the content blocks, none when the content is a plain string.
func (m apiMessage) blocks() []contentBlock {
	var blocks []contentBlock
	if json.Unmarshal(m.Content, &blocks) != nil {
		return nil
	}
	return blocks
}

// contentBlock is a block of content: text, thinking, image, tool_use or tool_result.
type contentBlock struct {
	Type      string          `json:"type"`
	Text      string          `json:"text"`
	ID        string          `json:"id"`
	Name      string          `json:"name"`
	Input     json.RawMessage `json:"input"`
	ToolUseID string          `json:"tool_use_id"`
	Content   json.RawMessage `json:"content"`
	IsError   bool            `json:"is_error"`
	// Source is where the content of an image or a document block is, read only by those who need
	// it: another kind of block may give the name another shape, which would leave the blocks of
	// its message unreadable.
	Source json.RawMessage `json:"source"`
}

// imageSource is the source of an image block that holds its image, in base64, as those of the
// images the user gave.
type imageSource struct {
	Type      string `json:"type"`
	MediaType string `json:"media_type"`
	// Data is the image in base64, decoded only by those who read it: an image that does not decode
	// leaves the others of its message readable.
	Data string `json:"data"`
}

// streamEvent is an event of the streaming Messages API.
type streamEvent struct {
	Type         string       `json:"type"`
	Index        int          `json:"index"`
	Message      apiMessage   `json:"message"`
	ContentBlock contentBlock `json:"content_block"`
	Delta        struct {
		Type        string `json:"type"`
		Text        string `json:"text"`
		PartialJSON string `json:"partial_json"`
	} `json:"delta"`
	Usage sdkUsage `json:"usage"`
}
