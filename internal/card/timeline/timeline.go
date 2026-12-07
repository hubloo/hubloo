// Package timeline is the card of the tool show_timeline: events in the order they happened. It is
// the reference of an element that shows: a Kind whose Build validates the input and makes the
// body, with a plain-text fallback for an app that cannot draw it.
package timeline

import (
	"context"
	"encoding/json"
	"fmt"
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
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Events) == 0 || len(in.Events) > MaxEvents {
		return card.Draft{}, card.Invalid("the timeline needs 1 to %d events, not %d", MaxEvents, len(in.Events))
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
		return nil, time.Time{}, card.Invalid("at %q is not an RFC 3339 time, such as 2026-12-07T09:30:00Z", e.At)
	}
	title, err := card.Required("title", e.Title, MaxEventTitleLength)
	if err != nil {
		return nil, time.Time{}, err
	}
	detail := strings.TrimSpace(e.Detail)
	if !text.Fits(detail, MaxDetailLength) {
		return nil, time.Time{}, card.Invalid("the detail has more than %d characters", MaxDetailLength)
	}
	status, err := parseStatus(e.Status)
	if err != nil {
		return nil, time.Time{}, err
	}
	if len(e.Links) > MaxLinks {
		return nil, time.Time{}, card.Invalid("an event holds at most %d links, not %d", MaxLinks, len(e.Links))
	}
	links := make([]*hubloov1.CardLink, 0, len(e.Links))
	for _, l := range e.Links {
		built, err := card.Link(l.Label, l.URL)
		if err != nil {
			return nil, time.Time{}, err
		}
		links = append(links, built)
	}
	return &hubloov1.TimelineEvent{
		Time:   timestamppb.New(at),
		Title:  title,
		Detail: detail,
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
		return 0, card.Invalid("the status %q is none of neutral, success, attention and failure", s)
	}
	return status, nil
}
