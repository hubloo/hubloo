// Package builtin holds the tools every session offers its agent: naming the session and saying it
// is complete.
package builtin

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"unicode"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the built-in tools in the group of agenttools; it needs a SessionUpdater.
var Module = fx.Module("agenttools-builtin", fx.Provide(
	agenttools.AsTool(NewSetTitle),
	agenttools.AsTool(NewCompleteSession),
))

const (
	// MaxTitleLength is the most characters a title holds; a longer one is cut.
	MaxTitleLength = 120
	// MaxSummaryLength is the most characters a summary holds.
	MaxSummaryLength = 4000
)

// SessionUpdater changes a session on behalf of its agent.
type SessionUpdater interface {
	// SetTitle renames the session.
	SetTitle(ctx context.Context, userID, sessionID, title string) error
	// Complete marks the session as complete, with what was done, once the turn of the agent ends.
	Complete(ctx context.Context, userID, sessionID, summary string) error
}

// NewSetTitle returns the tool set_title, which renames the session.
func NewSetTitle(updater SessionUpdater) agenttools.Tool {
	return &setTitle{updater: updater}
}

// NewCompleteSession returns the tool complete_session, which marks the session as complete.
//
// The card that sums up a session is shown by this tool, never by a second complete_session, which
// the registry refuses under the same name: the element of that card changes this tool, and keeps
// working the call the agent makes without one (docs/cards.md).
func NewCompleteSession(updater SessionUpdater) agenttools.Tool {
	return &completeSession{updater: updater}
}

type setTitle struct {
	updater SessionUpdater
}

func (t *setTitle) Name() string { return "set_title" }

func (t *setTitle) Description() string {
	return "Sets the title of the session: a few words naming what the session works on."
}

func (t *setTitle) InputSchema() json.RawMessage {
	return json.RawMessage(`{"type":"object","properties":{"title":{"type":"string",` +
		`"description":"The title, a few words; past 120 characters it is cut.","minLength":1}},` +
		`"required":["title"],"additionalProperties":false}`)
}

func (t *setTitle) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	var input struct {
		Title string `json:"title"`
	}
	if err := agenttools.DecodeInput(inv, &input); err != nil {
		return agenttools.Result{}, err
	}
	title := strings.TrimSpace(input.Title)
	if title == "" {
		return agenttools.Result{}, fmt.Errorf("%w: the title is empty", agenttools.ErrInvalidInput)
	}
	// A title too long is cut rather than refused: the agent would only spend a turn shortening it.
	title = cut(title, MaxTitleLength)
	if err := t.updater.SetTitle(ctx, inv.UserID, inv.SessionID, title); err != nil {
		return agenttools.Result{}, fmt.Errorf("set the title of the session: %w", err)
	}
	return agenttools.Result{Output: "The title is set."}, nil
}

type completeSession struct {
	updater SessionUpdater
}

func (t *completeSession) Name() string { return "complete_session" }

func (t *completeSession) Description() string {
	return "Marks the session as complete, with a summary of what was done."
}

func (t *completeSession) InputSchema() json.RawMessage {
	return json.RawMessage(`{"type":"object","properties":{"summary":{"type":"string",` +
		`"description":"What was done, for the user.","minLength":1,"maxLength":4000}},` +
		`"required":["summary"],"additionalProperties":false}`)
}

func (t *completeSession) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	var input struct {
		Summary string `json:"summary"`
	}
	if err := agenttools.DecodeInput(inv, &input); err != nil {
		return agenttools.Result{}, err
	}
	summary, err := bounded("summary", input.Summary, MaxSummaryLength)
	if err != nil {
		return agenttools.Result{}, err
	}
	if err := t.updater.Complete(ctx, inv.UserID, inv.SessionID, summary); err != nil {
		return agenttools.Result{}, fmt.Errorf("complete the session: %w", err)
	}
	return agenttools.Result{Output: "The session is complete."}, nil
}

// cut shortens value to maxLength characters, the last one an ellipsis, when it holds more.
func cut(value string, maxLength int) string {
	if text.Fits(value, maxLength) {
		return value
	}
	return strings.TrimRightFunc(text.Head(value, maxLength-1), unicode.IsSpace) + "…"
}

// bounded trims value and checks it holds 1 to maxLength characters.
func bounded(field, value string, maxLength int) (string, error) {
	trimmed := strings.TrimSpace(value)
	switch {
	case trimmed == "":
		return "", fmt.Errorf("%w: the %s is empty", agenttools.ErrInvalidInput, field)
	case !text.Fits(trimmed, maxLength):
		return "", fmt.Errorf("%w: the %s has more than %d characters", agenttools.ErrInvalidInput, field, maxLength)
	}
	return trimmed, nil
}
