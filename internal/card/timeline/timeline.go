// Package timeline is the card of the tool show_timeline: events in the order they happened. It is
// the reference of an element that shows: a Kind whose Build validates the input and makes the
// body, with a plain-text fallback for an app that cannot draw it.
package timeline

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"strings"
	"time"

	"go.uber.org/fx"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool show_timeline in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-timeline", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the timeline holds.
	MaxTitleLength = 120
	// MaxEvents is the most events a timeline holds.
	MaxEvents = 30
	// MaxEventTitleLength is the most characters the title of an event holds.
	MaxEventTitleLength = 200
	// MaxDetailLength is the most characters the detail of an event holds.
	MaxDetailLength = 500
	// MaxLinks is the most links an event holds.
	MaxLinks = 4
	// MaxLabelLength is the most characters the label of a link holds.
	MaxLabelLength = 80
	// MaxURLLength is the most characters the address of a link holds.
	MaxURLLength = 2000
)

// statuses are the statuses the agent names, by the status they stand for.
var statuses = map[string]hubloov1.TimelineStatus{
	"neutral":   hubloov1.TimelineStatus_TIMELINE_STATUS_NEUTRAL,
	"success":   hubloov1.TimelineStatus_TIMELINE_STATUS_SUCCESS,
	"attention": hubloov1.TimelineStatus_TIMELINE_STATUS_ATTENTION,
	"failure":   hubloov1.TimelineStatus_TIMELINE_STATUS_FAILURE,
}

// New returns the tool show_timeline, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_timeline.
type input struct {
	Title  string  `json:"title"`
	Events []event `json:"events"`
}

// event is one event of the input, as the agent writes it.
type event struct {
	At     string `json:"at"`
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Status string `json:"status"`
	Links  []link `json:"links"`
}

// link is a link of an event of the input.
type link struct {
	Label string `json:"label"`
	URL   string `json:"url"`
}

// kind is the Kind of the cards of show_timeline.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_timeline",
		Description: "Shows a card with events in the order they happened: what a build, a deploy, an " +
			"incident or your own work went through, with the time, a short title and how each went. " +
			"Use it to tell a sequence the user should follow at a glance, rather than a list in prose.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the timeline is about, a few words.","minLength":1,"maxLength":120},` +
			`"events":{"type":"array","description":"The events, oldest first.","minItems":1,"maxItems":30,` +
			`"items":{"type":"object","properties":{` +
			`"at":{"type":"string","description":"When it happened, as RFC 3339, such as 2026-12-07T09:30:00Z."},` +
			`"title":{"type":"string","description":"What happened, in a few words.","minLength":1,"maxLength":200},` +
			`"detail":{"type":"string","description":"More about it, in plain text.","maxLength":500},` +
			`"status":{"type":"string","enum":["neutral","success","attention","failure"],"description":"How it went; neutral when omitted."},` +
			`"links":{"type":"array","description":"Links about the event, http or https.","maxItems":4,` +
			`"items":{"type":"object","properties":{` +
			`"label":{"type":"string","minLength":1,"maxLength":80},` +
			`"url":{"type":"string","maxLength":2000}},` +
			`"required":["label","url"],"additionalProperties":false}}},` +
			`"required":["at","title"],"additionalProperties":false}}},` +
			`"required":["title","events"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Events) == 0 || len(in.Events) > MaxEvents {
		return card.Draft{}, invalid("the timeline needs 1 to %d events, not %d", MaxEvents, len(in.Events))
	}
	body := &hubloov1.TimelineCard{}
	lines := make([]string, 0, len(in.Events))
	for i, e := range in.Events {
		built, at, err := buildEvent(e)
		if err != nil {
			return card.Draft{}, fmt.Errorf("event %d: %w", i+1, err)
		}
		body.Events = append(body.Events, built)
		lines = append(lines, at.Format("15:04")+" "+built.GetTitle())
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "clock",
		Body:     card.Body{Timeline: body},
	}, nil
}

// buildEvent checks e and makes its message; it also returns the time of e, which the fallback
// text shows.
func buildEvent(e event) (*hubloov1.TimelineEvent, time.Time, error) {
	at, err := time.Parse(time.RFC3339, e.At)
	if err != nil {
		return nil, time.Time{}, invalid("at %q is not an RFC 3339 time, such as 2026-12-07T09:30:00Z", e.At)
	}
	title, err := required("title", e.Title, MaxEventTitleLength)
	if err != nil {
		return nil, time.Time{}, err
	}
	if !text.Fits(e.Detail, MaxDetailLength) {
		return nil, time.Time{}, invalid("the detail has more than %d characters", MaxDetailLength)
	}
	status, err := parseStatus(e.Status)
	if err != nil {
		return nil, time.Time{}, err
	}
	if len(e.Links) > MaxLinks {
		return nil, time.Time{}, invalid("an event holds at most %d links, not %d", MaxLinks, len(e.Links))
	}
	links := make([]*hubloov1.CardLink, 0, len(e.Links))
	for _, l := range e.Links {
		built, err := buildLink(l)
		if err != nil {
			return nil, time.Time{}, err
		}
		links = append(links, built)
	}
	return &hubloov1.TimelineEvent{
		Time:   timestamppb.New(at),
		Title:  title,
		Detail: strings.TrimSpace(e.Detail),
		Status: status,
		Links:  links,
	}, at, nil
}

// parseStatus returns the status named by s, neutral for an empty one.
func parseStatus(s string) (hubloov1.TimelineStatus, error) {
	if s == "" {
		return hubloov1.TimelineStatus_TIMELINE_STATUS_NEUTRAL, nil
	}
	status, ok := statuses[s]
	if !ok {
		return 0, invalid("the status %q is none of neutral, success, attention and failure", s)
	}
	return status, nil
}

// buildLink checks l, whose address opens only over http or https.
func buildLink(l link) (*hubloov1.CardLink, error) {
	label, err := required("link label", l.Label, MaxLabelLength)
	if err != nil {
		return nil, err
	}
	if !text.Fits(l.URL, MaxURLLength) {
		return nil, invalid("a link address has more than %d characters", MaxURLLength)
	}
	u, err := url.Parse(l.URL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return nil, invalid("the link address %q is not an http or https address", l.URL)
	}
	return &hubloov1.CardLink{Label: label, Url: l.URL}, nil
}

// required trims value and checks it holds 1 to maxLength characters.
func required(field, value string, maxLength int) (string, error) {
	trimmed := strings.TrimSpace(value)
	switch {
	case trimmed == "":
		return "", invalid("the %s is empty", field)
	case !text.Fits(trimmed, maxLength):
		return "", invalid("the %s has more than %d characters", field, maxLength)
	}
	return trimmed, nil
}

// invalid is an error the agent reads to fix its input.
func invalid(format string, args ...any) error {
	return fmt.Errorf("%w: %s", agenttools.ErrInvalidInput, fmt.Sprintf(format, args...))
}
