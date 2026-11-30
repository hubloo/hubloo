package claudecode

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/executor"
)

func TestATurnReportsTheContextItFills(t *testing.T) {
	tr, _ := busy(t)

	updates := feed(t, tr, "text_streamed.jsonl")

	assert.Equal(t, []executor.Usage{{ContextTokens: 4326, ContextWindow: 200000}}, ofType[executor.Usage](updates))
}

func TestTheContextWindowIsTheOneOfTheModelOfTheSession(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"system","subtype":"init","session_id":"s1","model":"claude-haiku"}`))
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m1","content":[],"usage":{"input_tokens":100,"output_tokens":20}}}`))

	updates := tr.event(agentEvent(`{"type":"result","subtype":"success","modelUsage":` +
		`{"claude-opus":{"contextWindow":1000000},"claude-haiku":{"contextWindow":200000}}}`))

	assert.Equal(t, []executor.Usage{{ContextTokens: 120, ContextWindow: 200000}}, ofType[executor.Usage](updates))
}

func TestTheSameUsageIsReportedOnce(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"assistant","message":{"id":"m1","content":[],"usage":{"input_tokens":100}}}`))
	first := tr.event(agentEvent(`{"type":"result","subtype":"success"}`))

	again := tr.event(agentEvent(`{"type":"result","subtype":"success"}`))

	assert.Equal(t, []executor.Usage{{ContextTokens: 100}}, ofType[executor.Usage](first))
	assert.Empty(t, ofType[executor.Usage](again))
}

func TestTheCallsOfASubAgentLeaveTheContextAlone(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"assistant","parent_tool_use_id":"toolu_1",` +
		`"message":{"id":"m1","content":[],"usage":{"input_tokens":100}}}`))

	updates := tr.event(agentEvent(`{"type":"result","subtype":"success"}`))

	assert.Empty(t, ofType[executor.Usage](updates))
}

func TestTheLimitsAreReportedAsTheyChange(t *testing.T) {
	tr, _ := busy(t)
	reset := time.Unix(1795964400, 0).UTC()

	week := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":` +
		`{"status":"allowed","rateLimitType":"seven_day","utilization":0.42}}`))
	session := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":` +
		`{"status":"allowed_warning","rateLimitType":"five_hour","utilization":1.3,"resetsAt":1795964400}}`))
	custom := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":` +
		`{"status":"allowed","rateLimitType":"a_new_one","utilization":-1}}`))
	same := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":` +
		`{"status":"allowed","rateLimitType":"seven_day","utilization":0.42}}`))

	assert.Equal(t, []executor.Limits{{Limits: []executor.Limit{{Kind: "seven_day", Fraction: 0.42}}}},
		ofType[executor.Limits](week))
	assert.Equal(t, []executor.Limits{{Limits: []executor.Limit{
		{Kind: "five_hour", Fraction: 1, Reset: reset},
		{Kind: "seven_day", Fraction: 0.42},
	}}}, ofType[executor.Limits](session))
	assert.Equal(t, executor.Limit{Kind: "a_new_one"}, ofType[executor.Limits](custom)[0].Limits[2])
	assert.Empty(t, ofType[executor.Limits](same))
}

func TestALimitWithoutItsUseSaysNothing(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}`))
	none := tr.event(agentEvent(`{"type":"rate_limit_event"}`))

	assert.Empty(t, ofType[executor.Limits](updates))
	assert.Empty(t, ofType[executor.Limits](none))
}
