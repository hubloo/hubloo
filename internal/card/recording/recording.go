// Package recording is the card of the tool show_recording: a video the agent recorded, which the
// user plays in the conversation and jumps through by its chapters.
package recording

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"path"
	"strings"
	"time"

	"go.uber.org/fx"
	"google.golang.org/protobuf/types/known/durationpb"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Module provides the tool show_recording in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-recording", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the recording holds.
	MaxTitleLength = 120
	// MaxPathLength is the most characters the path of the video holds.
	MaxPathLength = 1024
	// MaxChapters is the most chapters a recording holds.
	MaxChapters = 12
	// MaxLabelLength is the most characters the label of a chapter holds.
	MaxLabelLength = 80
	// MaxChapterStart is the latest a chapter starts, past the length of any recording a card holds.
	MaxChapterStart = 24 * time.Hour
)

// videoExtensions are the extensions of the videos the app plays: an MP4 or a QuickTime movie. The
// path is checked before the file is copied, so a call that names another file copies nothing.
var videoExtensions = map[string]bool{".mp4": true, ".m4v": true, ".mov": true}

// New returns the tool show_recording, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_recording.
type input struct {
	Title    string    `json:"title"`
	Path     string    `json:"path"`
	Chapters []chapter `json:"chapters"`
}

// chapter is one chapter of the input, as the agent writes it. At is a pointer so that a chapter
// without a start is refused rather than read as the start of the video.
type chapter struct {
	At    *float64 `json:"at"`
	Label string   `json:"label"`
}

// kind is the Kind of the cards of show_recording.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_recording",
		Description: "Shows a card with a video you recorded, such as the screen of a simulator or a " +
			"browser while you walked through a flow, which the user plays in the conversation and " +
			"jumps through by its chapters. Use it to show how something behaves over time, a bug you " +
			"reproduced or a flow you built, rather than describing it. The video is an MP4 or a " +
			"QuickTime movie of the worksite, of 25 MB at most; show an image or a GIF with show_image.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the recording shows, a few words.","minLength":1,"maxLength":120},` +
			`"path":{"type":"string","description":"The video, relative to the worksite: an .mp4, .m4v or .mov file.","minLength":1,"maxLength":1024},` +
			`"chapters":{"type":"array","description":"The moments the user jumps to, in the order they start.","maxItems":12,` +
			`"items":{"type":"object","properties":{` +
			`"at":{"type":"number","description":"When it starts, in seconds from the start of the video, such as 9.5.","minimum":0},` +
			`"label":{"type":"string","description":"What happens then, in a few words.","minLength":1,"maxLength":80}},` +
			`"required":["at","label"],"additionalProperties":false}}},` +
			`"required":["title","path"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	chapters, err := buildChapters(in.Chapters)
	if err != nil {
		return card.Draft{}, err
	}
	file, err := card.Required("path", in.Path, MaxPathLength)
	if err != nil {
		return card.Draft{}, err
	}
	if !videoExtensions[strings.ToLower(path.Ext(file))] {
		return card.Draft{}, card.Invalid("%q is not a video: show an .mp4, .m4v or .mov file, an image with show_image", file)
	}
	asset, err := site.Asset(ctx, file, 0)
	if err != nil {
		return card.Draft{}, fmt.Errorf("copy the video: %w", err)
	}
	if !strings.HasPrefix(asset.GetMediaType(), "video/") {
		return card.Draft{}, card.Invalid("%q holds %s, not a video", file, asset.GetMediaType())
	}
	lines := []string{asset.GetName()}
	for _, c := range chapters {
		lines = append(lines, clock(c.GetAt().AsDuration())+" "+c.GetLabel())
	}
	return card.Draft{
		Title:    title,
		Fallback: strings.Join(lines, "\n"),
		Symbol:   "film",
		Body:     card.Body{Recording: &hubloov1.RecordingCard{AssetId: asset.GetAssetId(), Chapters: chapters}},
		Assets:   []*hubloov1.CardAsset{asset},
	}, nil
}

// buildChapters checks the chapters of the input and makes their messages: each starts after the
// one before, to the millisecond.
func buildChapters(in []chapter) ([]*hubloov1.RecordingChapter, error) {
	if len(in) > MaxChapters {
		return nil, card.Invalid("a recording holds at most %d chapters, not %d", MaxChapters, len(in))
	}
	chapters := make([]*hubloov1.RecordingChapter, 0, len(in))
	previous := time.Duration(-1)
	for i, c := range in {
		at, err := start(c.At)
		if err != nil {
			return nil, fmt.Errorf("chapter %d: %w", i+1, err)
		}
		if at <= previous {
			return nil, card.Invalid("chapter %d starts at %s, not after the chapter before", i+1, clock(at))
		}
		label, err := card.Required("chapter label", c.Label, MaxLabelLength)
		if err != nil {
			return nil, fmt.Errorf("chapter %d: %w", i+1, err)
		}
		chapters = append(chapters, &hubloov1.RecordingChapter{At: durationpb.New(at), Label: label})
		previous = at
	}
	return chapters, nil
}

// start returns the start of a chapter at seconds from the start of the video, to the millisecond.
func start(seconds *float64) (time.Duration, error) {
	switch {
	case seconds == nil:
		return 0, card.Invalid("at is missing: the start of the chapter, in seconds")
	case *seconds < 0 || *seconds > MaxChapterStart.Seconds():
		return 0, card.Invalid("at %g is not a start between 0 and %g seconds", *seconds, MaxChapterStart.Seconds())
	}
	return time.Duration(math.Round(*seconds*1000)) * time.Millisecond, nil
}

// clock writes d as a player does, to the second below: 0:09, 1:05:00.
func clock(d time.Duration) string {
	total := int(d / time.Second)
	hours, minutes, seconds := total/3600, total/60%60, total%60
	if hours > 0 {
		return fmt.Sprintf("%d:%02d:%02d", hours, minutes, seconds)
	}
	return fmt.Sprintf("%d:%02d", minutes, seconds)
}
