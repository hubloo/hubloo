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

	assert.Equal(t, []executor.Limits{{Limits: []executor.Limit{
		{Kind: "seven_day", Fraction: 0.42, Status: executor.LimitAllowed},
	}}}, ofType[executor.Limits](week))
	assert.Equal(t, []executor.Limits{{Limits: []executor.Limit{
		{Kind: "five_hour", Fraction: 1, Reset: reset, Status: executor.LimitWarning},
		{Kind: "seven_day", Fraction: 0.42, Status: executor.LimitAllowed},
	}}}, ofType[executor.Limits](session))
	assert.Equal(t, executor.Limit{Kind: "a_new_one", Status: executor.LimitAllowed},
		ofType[executor.Limits](custom)[0].Limits[2])
	assert.Empty(t, ofType[executor.Limits](same))
}

func TestALimitWithoutItsUseSaysNothing(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}`))
	none := tr.event(agentEvent(`{"type":"rate_limit_event"}`))

	assert.Empty(t, ofType[executor.Limits](updates))
	assert.Empty(t, ofType[executor.Limits](none))
}

func TestTheLimitsAreReadFromTheWindowsOfTheAgent(t *testing.T) {
	tr, _ := busy(t)
	session := time.Unix(1795964400, 0).UTC()
	week := time.Unix(1796137200, 0).UTC()

	updates := ofType[executor.Limits](feed(t, tr, "rate_limits.jsonl"))

	assert.Equal(t, []executor.Limits{
		{Limits: []executor.Limit{{Kind: "seven_day", Fraction: 0.3757, Reset: week, Status: executor.LimitAllowed}}},
		{Limits: []executor.Limit{
			{Kind: "five_hour", Fraction: 0.81, Reset: session, Status: executor.LimitWarning},
			{Kind: "seven_day", Fraction: 0.3771, Reset: week, Status: executor.LimitAllowed},
		}},
		{Limits: []executor.Limit{
			{Kind: "five_hour", Fraction: 0.81, Reset: session, Status: executor.LimitWarning},
			{Kind: "seven_day", Fraction: 0.3771, Reset: week, Status: executor.LimitAllowed},
			{Kind: "seven_day_opus", Fraction: 1, Reset: week, Status: executor.LimitReached},
		}},
	}, updates, "the last event repeats what is known")
}

func TestAWindowWithoutItsUseIsLeftOut(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed",` +
		`"rateLimitType":"seven_day","unifiedWindows":{"seven_day":{"resetsAt":1796137200},"":{"utilization":0.5},` +
		`"five_hour":{"utilization":0.2}}}}`))

	assert.Equal(t, []executor.Limits{{Limits: []executor.Limit{{Kind: "five_hour", Fraction: 0.2}}}},
		ofType[executor.Limits](updates))
}

func TestAStatusDoesNotOutliveItsWindow(t *testing.T) {
	tr, _ := busy(t)
	tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"five_hour",` +
		`"unifiedWindows":{"five_hour":{"utilization":1,"resetsAt":1795964400}}}}`))

	same := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"seven_day",` +
		`"unifiedWindows":{"five_hour":{"utilization":1,"resetsAt":1795964400},"seven_day":{"utilization":0.4}}}}`))
	reset := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"seven_day",` +
		`"unifiedWindows":{"five_hour":{"utilization":0.02,"resetsAt":1795982400},"seven_day":{"utilization":0.4}}}}`))

	assert.Equal(t, executor.LimitReached, ofType[executor.Limits](same)[0].Limits[0].Status, "the window has not reset")
	assert.Equal(t, executor.Limit{Kind: "five_hour", Fraction: 0.02, Reset: time.Unix(1795982400, 0).UTC()},
		ofType[executor.Limits](reset)[0].Limits[0])
}

func TestARefusalWithoutItsUseIsASpentLimit(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"rejected",` +
		`"rateLimitType":"five_hour","resetsAt":1795964400}}`))

	assert.Equal(t, []executor.Limits{{Limits: []executor.Limit{{
		Kind: "five_hour", Fraction: 1, Reset: time.Unix(1795964400, 0).UTC(), Status: executor.LimitReached,
	}}}}, ofType[executor.Limits](updates))
}

func TestAResetInMillisecondsIsRead(t *testing.T) {
	tr, _ := busy(t)

	updates := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed",` +
		`"rateLimitType":"seven_day","utilization":0.4,"resetsAt":1796137200000}}`))

	assert.Equal(t, time.Unix(1796137200, 0).UTC(), ofType[executor.Limits](updates)[0].Limits[0].Reset)
}

func TestAResetWithAFractionRoundsToTheNearestSecond(t *testing.T) {
	for _, at := range []string{"1796137199.9", "1796137200.2", "1796137199999.6"} {
		tr, _ := busy(t)

		updates := tr.event(agentEvent(`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed",` +
			`"rateLimitType":"seven_day","utilization":0.4,"resetsAt":` + at + `}}`))

		assert.Equal(t, time.Unix(1796137200, 0).UTC(), ofType[executor.Limits](updates)[0].Limits[0].Reset, at)
	}
}
