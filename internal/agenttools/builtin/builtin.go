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
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/summary"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the built-in tools in the group of agenttools; it needs a SessionUpdater, and the
// card.Cards complete_session shows its summary card with.
var Module = fx.Module("agenttools-builtin", fx.Provide(
	agenttools.AsTool(NewSetTitle),
	agenttools.AsTool(NewCompleteSession),
))

// MaxTitleLength is the most characters a title holds; a longer one is cut.
const MaxTitleLength = 120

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

// NewCompleteSession returns the tool complete_session, which marks the session as complete and
// shows its summary card through cards.
//
// The card that sums up a session is shown by this tool, never by a second complete_session, which
// the registry refuses under the same name: the element of that card changes this tool, and keeps
// working the call the agent makes without one (docs/cards.md).
func NewCompleteSession(updater SessionUpdater, cards card.Cards) agenttools.Tool {
	return &completeSession{card: summary.NewCard(completing{Cards: cards, updater: updater})}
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

// completeSession is the tool complete_session: the tool of the summary card, which takes its
// input, whose call completes the session as it shows the card.
type completeSession struct {
	card agenttools.Tool
}

func (t *completeSession) Name() string { return t.card.Name() }

func (t *completeSession) Description() string { return t.card.Description() }

func (t *completeSession) InputSchema() json.RawMessage { return t.card.InputSchema() }

func (t *completeSession) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	if _, err := t.card.Call(ctx, inv); err != nil {
		return agenttools.Result{}, err
	}
	return agenttools.Result{Output: "The session is complete."}, nil
}

// completing shows the summary card of a session once it completed the session with the summary of
// the card: the card is built, its input checked, before the session completes, and a session the
// updater fails to complete shows no card.
type completing struct {
	card.Cards
	updater SessionUpdater
}

func (c completing) Show(ctx context.Context, inv agenttools.Invocation, d card.Draft) (*hubloov1.Card, error) {
	if err := c.updater.Complete(ctx, inv.UserID, inv.SessionID, d.Body.Summary.GetSummary()); err != nil {
		return nil, fmt.Errorf("complete the session: %w", err)
	}
	return c.Cards.Show(ctx, inv, d)
}

// cut shortens value to maxLength characters, the last one an ellipsis, when it holds more.
func cut(value string, maxLength int) string {
	if text.Fits(value, maxLength) {
		return value
	}
	return strings.TrimRightFunc(text.Head(value, maxLength-1), unicode.IsSpace) + "…"
}
