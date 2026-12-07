package card

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"sync"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// AsTool returns the tool of the agent that shows the cards of k through cards. When k is also an
// Asking, the tool waits for the answer of the user and returns what the kind replies; such a tool
// is an agenttools.Waiting that waits for the user.
func AsTool[In any](k Kind[In], cards Cards) agenttools.Tool {
	base := kindTool[In]{kind: k, cards: cards, tool: k.Tool()}
	if asking, ok := k.(Asking[In]); ok {
		return &askTool[In]{kindTool: base, asking: asking}
	}
	return &showTool[In]{kindTool: base}
}

// kindTool is what the tools of every kind share: their description, and the draft of a call.
type kindTool[In any] struct {
	kind  Kind[In]
	cards Cards
	tool  Tool
}

func (t *kindTool[In]) Name() string { return t.tool.Name }

func (t *kindTool[In]) Description() string { return t.tool.Description }

func (t *kindTool[In]) InputSchema() json.RawMessage { return t.tool.InputSchema }

// draft decodes the input of inv and builds the card of the kind through site, the site of the
// call: the draft, and the card it describes, which checks its body before the card is shown.
func (t *kindTool[In]) draft(ctx context.Context, inv agenttools.Invocation, site *callSite) (Draft, *hubloov1.Card, error) {
	var in In
	if err := agenttools.DecodeInput(inv, &in); err != nil {
		return Draft{}, nil, err
	}
	worksite, err := t.cards.Site(ctx, inv)
	if err != nil {
		return Draft{}, nil, forAgent("open the worksite", err)
	}
	site.Site = worksite
	d, err := t.kind.Build(ctx, site, in)
	if err != nil {
		return Draft{}, nil, forAgent("build the card", err)
	}
	c, err := d.Card()
	if err != nil {
		return Draft{}, nil, fmt.Errorf("build the card: %w", err)
	}
	return d, c, nil
}

// discard deletes the assets site copied during a call that shows no card, so that a card refused
// leaves none counted against the session, whenever its kind copied them. It runs even once the
// call is cancelled, which may be why it shows none.
func (t *kindTool[In]) discard(ctx context.Context, inv agenttools.Invocation, site *callSite) {
	if copied := site.copies(); len(copied) > 0 {
		t.cards.Discard(context.WithoutCancel(ctx), inv, copied)
	}
}

// callSite is the site of one call of a tool, which records the assets it copies: each is new to
// the call, never one a card shown before holds.
type callSite struct {
	Site
	mu     sync.Mutex
	copied []string
}

func (s *callSite) Asset(ctx context.Context, path string, limit int64) (*hubloov1.CardAsset, error) {
	a, err := s.Site.Asset(ctx, path, limit)
	if err != nil {
		return nil, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.copied = append(s.copied, a.GetAssetId())
	return a, nil
}

// copies returns the ids of the assets the site copied.
func (s *callSite) copies() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.copied)
}

// forAgent wraps in agenttools.ErrInvalidInput the errors of the site the agent can fix by changing
// its input: a path outside the worksite, a file too large or of a media type the app does not draw.
func forAgent(doing string, err error) error {
	if errors.Is(err, agenttools.ErrInvalidInput) {
		return err
	}
	for _, fixable := range []error{ErrOutsideSite, ErrAssetTooLarge, ErrUnsupportedMedia} {
		if errors.Is(err, fixable) {
			return fmt.Errorf("%w: %w", agenttools.ErrInvalidInput, err)
		}
	}
	return fmt.Errorf("%s: %w", doing, err)
}

// showTool is the tool of a kind that shows its card and returns at once.
type showTool[In any] struct {
	kindTool[In]
}

func (t *showTool[In]) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	site := &callSite{}
	d, _, err := t.draft(ctx, inv, site)
	if err != nil {
		t.discard(ctx, inv, site)
		return agenttools.Result{}, err
	}
	if _, err := t.cards.Show(ctx, inv, d); err != nil {
		t.discard(ctx, inv, site)
		return agenttools.Result{}, fmt.Errorf("show the card: %w", err)
	}
	return agenttools.Result{Output: "The card is shown."}, nil
}

// askTool is the tool of a kind that asks the user and waits for the answer.
type askTool[In any] struct {
	kindTool[In]
	asking Asking[In]
}

func (t *askTool[In]) WaitsForUser() bool { return true }

func (t *askTool[In]) Call(ctx context.Context, inv agenttools.Invocation) (agenttools.Result, error) {
	site := &callSite{}
	d, asked, err := t.draft(ctx, inv, site)
	if err != nil {
		t.discard(ctx, inv, site)
		return agenttools.Result{}, err
	}
	// A key would let a later card replace this one while the agent waits for its answer.
	if d.Key != "" {
		t.discard(ctx, inv, site)
		return agenttools.Result{}, fmt.Errorf("%w: a card that asks takes no key", agenttools.ErrInvalidInput)
	}
	check := func(a *hubloov1.CardAnswer) error {
		_, err := t.asking.Reply(ctx, asked, a)
		return err
	}
	c, err := t.cards.Ask(ctx, inv, d, check)
	if err != nil {
		// A card shown keeps its assets, even once its end could not be stored.
		if c == nil {
			t.discard(ctx, inv, site)
		}
		return agenttools.Result{}, fmt.Errorf("ask the user: %w", err)
	}
	out, err := t.reply(ctx, c)
	if err != nil {
		return agenttools.Result{}, err
	}
	return agenttools.Result{Output: out}, nil
}

// reply is what the agent reads of how the card c ended.
func (t *askTool[In]) reply(ctx context.Context, c *hubloov1.Card) (string, error) {
	switch c.GetState() {
	case hubloov1.CardState_CARD_STATE_ANSWERED:
		if typed, ok := c.GetAnswer().GetAnswer().(*hubloov1.CardAnswer_Text); ok {
			return "The user answered in their own words: " + typed.Text, nil
		}
		out, err := t.asking.Reply(ctx, c, c.GetAnswer())
		if err != nil {
			return "", fmt.Errorf("reply to the answer: %w", err)
		}
		return out, nil
	case hubloov1.CardState_CARD_STATE_DECLINED:
		if comment := c.GetAnswer().GetComment(); comment != "" {
			return "The user declined: " + comment, nil
		}
		return "The user declined.", nil
	case hubloov1.CardState_CARD_STATE_CANCELLED, hubloov1.CardState_CARD_STATE_LOST:
		return "The question was cancelled.", nil
	case hubloov1.CardState_CARD_STATE_UNSPECIFIED, hubloov1.CardState_CARD_STATE_SHOWN,
		hubloov1.CardState_CARD_STATE_WAITING:
		// No question ends in these states.
	}
	return "", fmt.Errorf("the question ended in the state %s", c.GetState())
}
