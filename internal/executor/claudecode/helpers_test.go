package claudecode

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

const testSession = "ses_test"

var epoch = time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)

// clock is a clock the test moves by hand.
type clock struct{ t time.Time }

func (c *clock) now() time.Time          { return c.t }
func (c *clock) advance(d time.Duration) { c.t = c.t.Add(d) }
func sequentialIDs() func() string {
	n := 0
	return func() string { n++; return fmt.Sprintf("itm_%d", n) }
}

// noTools is a registry of no tool.
func noTools(t *testing.T) agenttools.Registry {
	t.Helper()
	registry, err := agenttools.NewRegistryOf()
	require.NoError(t, err)
	return registry
}

func agentEvent(json string) *runnerv1.Event {
	return &runnerv1.Event{Event: &runnerv1.Event_AgentMessage{AgentMessage: &runnerv1.AgentMessage{Json: json}}}
}

func newTestTranslator() (*translator, *clock) {
	c := &clock{t: epoch}
	hidden := map[string]bool{
		"mcp__hubloo__set_title": true, "mcp__hubloo__complete_session": true, "mcp__hubloo__request_approval": true,
	}
	waiting := map[string]bool{"mcp__hubloo__request_approval": true}
	return newTranslator(testSession, c.now, sequentialIDs(), 30*time.Second, hidden, waiting), c
}

// feed gives the translator every message of a fixture, one per line.
func feed(t *testing.T, tr *translator, fixture string) []executor.Update {
	t.Helper()
	return feedEvery(t, tr, nil, 0, fixture)
}

// feedPaced gives the translator every message of a fixture, one per line, each after the
// activity may send its tokens again: every change of the activity goes out.
func feedPaced(t *testing.T, tr *translator, c *clock, fixture string) []executor.Update {
	t.Helper()
	return feedEvery(t, tr, c, activityTokenInterval, fixture)
}

// feedEvery gives the translator every message of a fixture, one per line, moving the clock by step
// before each.
func feedEvery(t *testing.T, tr *translator, c *clock, step time.Duration, fixture string) []executor.Update {
	t.Helper()
	file, err := os.Open(filepath.Join("testdata", fixture))
	require.NoError(t, err)
	defer file.Close()
	var updates []executor.Update
	scanner := bufio.NewScanner(file)
	scanner.Buffer(make([]byte, 0, 1<<20), 1<<20)
	for scanner.Scan() {
		if line := strings.TrimSpace(scanner.Text()); line != "" {
			if c != nil {
				c.advance(step)
			}
			updates = append(updates, tr.event(agentEvent(line))...)
		}
	}
	require.NoError(t, scanner.Err())
	return updates
}

// upserts returns the items upserted, in order.
func upserts(updates []executor.Update) []*hubloov1.Item {
	var items []*hubloov1.Item
	for _, u := range updates {
		if up, ok := u.(executor.ItemUpserted); ok {
			items = append(items, up.Item)
		}
	}
	return items
}

// final returns the last version of each item, in the order they first appeared.
func final(updates []executor.Update) []*hubloov1.Item {
	var order []string
	last := map[string]*hubloov1.Item{}
	for _, item := range upserts(updates) {
		if _, ok := last[item.GetId()]; !ok {
			order = append(order, item.GetId())
		}
		last[item.GetId()] = item
	}
	items := make([]*hubloov1.Item, 0, len(order))
	for _, id := range order {
		items = append(items, last[id])
	}
	return items
}

func states(updates []executor.Update) []hubloov1.SessionState {
	var out []hubloov1.SessionState
	for _, u := range updates {
		if s, ok := u.(executor.StateChanged); ok {
			out = append(out, s.State)
		}
	}
	return out
}

func activities(updates []executor.Update) []*hubloov1.Activity {
	var out []*hubloov1.Activity
	for _, u := range updates {
		if l, ok := u.(executor.Live); ok && l.Event.GetActivity() != nil {
			out = append(out, l.Event.GetActivity())
		}
	}
	return out
}

func phases(updates []executor.Update) []hubloov1.ActivityPhase {
	var out []hubloov1.ActivityPhase
	for _, a := range activities(updates) {
		out = append(out, a.GetPhase())
	}
	return out
}

func outputTokens(acts []*hubloov1.Activity) []int64 {
	out := make([]int64, 0, len(acts))
	for _, a := range acts {
		out = append(out, a.GetOutputTokens())
	}
	return out
}

func deltas(updates []executor.Update) []*hubloov1.TextDelta {
	var out []*hubloov1.TextDelta
	for _, u := range updates {
		if l, ok := u.(executor.Live); ok && l.Event.GetTextDelta() != nil {
			out = append(out, l.Event.GetTextDelta())
		}
	}
	return out
}

func toolCall(t *testing.T, items []*hubloov1.Item, toolUseID string) *hubloov1.ToolCall {
	t.Helper()
	for _, item := range items {
		if item.GetToolCall().GetToolUseId() == toolUseID {
			return item.GetToolCall()
		}
	}
	require.Failf(t, "no tool call", "%s", toolUseID)
	return nil
}

func ofType[T executor.Update](updates []executor.Update) []T {
	var out []T
	for _, u := range updates {
		if v, ok := u.(T); ok {
			out = append(out, v)
		}
	}
	return out
}
