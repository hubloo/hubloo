// Package card holds the cards: native content the agent of a session shows in the conversation
// through a tool of the service, and the questions it asks the user that way. Each kind of card is
// a Kind, which AsTool turns into the tool of the agent; Cards shows its cards, whatever kind.
package card

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

const (
	// MaxAssetBytes is the most bytes one asset holds: Site.Asset caps its limit there.
	MaxAssetBytes = 25 << 20
	// MaxSessionAssetBytes is the most bytes the assets of one session hold together.
	MaxSessionAssetBytes = 250 << 20
	// MaxReadBytes is the most bytes Site.Read returns, embedded in the card: it caps its limit
	// there.
	MaxReadBytes = 1 << 20
	// MaxCardBytes is the most bytes a card weighs encoded, its assets apart, which the service
	// serves on their own: a card is one item, sent whole in one frame of the stream at every
	// replay, and laid out whole in the conversation.
	MaxCardBytes = 1 << 20
	// ComponentVersion is the version of the catalogue of cards the cards of the service need,
	// which Cards gives every card. It increases when a card gains a property an older app would
	// draw wrong if it ignored it: such an app draws the card as its title and fallback text.
	ComponentVersion = 1
)

var (
	// ErrCardNotFound is returned for a card the session does not hold.
	ErrCardNotFound = errors.New("CARD_NOT_FOUND")
	// ErrCardNotWaiting is returned for an answer to a card that waits for none: it never asked,
	// or it already ended.
	ErrCardNotWaiting = errors.New("CARD_NOT_WAITING")
	// ErrInvalidAnswer is returned for an answer the card refuses; the card keeps waiting.
	ErrInvalidAnswer = errors.New("INVALID_ANSWER")
	// ErrOutsideSite is returned for a path that leaves the worksite of the session.
	ErrOutsideSite = errors.New("OUTSIDE_SITE")
	// ErrAssetTooLarge is returned for a file larger than a card may hold.
	ErrAssetTooLarge = errors.New("ASSET_TOO_LARGE")
	// ErrUnsupportedMedia is returned for a file of a media type the app does not draw.
	ErrUnsupportedMedia = errors.New("UNSUPPORTED_MEDIA")
)

// Kind is one kind of card: its tool, and how the input of the tool becomes a card. In is the
// input the agent gives, decoded from JSON with its unknown fields refused.
type Kind[In any] interface {
	// Tool names the tool and tells the agent when to use it.
	Tool() Tool
	// Build checks the input and makes the card, reading and copying files through the site. An
	// input it refuses wraps agenttools.ErrInvalidInput, whose text the agent reads to fix its call.
	Build(ctx context.Context, site Site, in In) (Draft, error)
}

// Asking is a Kind whose card asks the user, and whose tool waits for the answer. AsTool finds it
// by a type assertion, so a Reply of the wrong signature would silently make a tool that only
// shows: every asking kind asserts it implements Asking, as var _ card.Asking[input] = kind{}.
type Asking[In any] interface {
	Kind[In]
	// Reply checks the answer the user gave the card c, refusing one of another kind or one c does
	// not offer, and writes what the agent reads of it. It runs twice for one answer: as the check
	// of the answer, against c as drafted, without id, state or answer, its text discarded; then for
	// the text the agent reads, against c as it ended. So it is pure and reads only the body of c
	// and a. An error it returns never quotes the answer: the API tells the app that the card
	// refuses the answer, and nothing else of it.
	Reply(ctx context.Context, c *hubloov1.Card, a *hubloov1.CardAnswer) (string, error)
}

// Tool is what the agent knows of the tool of a Kind.
type Tool struct {
	// Name is the identifier of the tool, such as show_timeline.
	Name string
	// Description tells the agent what the card shows and when to use it.
	Description string
	// InputSchema is the JSON schema of the input, an object.
	InputSchema json.RawMessage
}

// Draft is the card a Kind builds; Cards gives it its id, its tool, its state and its version.
type Draft struct {
	// Key names the card within its session, empty for none: a card shown with the key of another
	// replaces it in place. A card that asks takes no key.
	Key string
	// Title is the title of the card.
	Title string
	// Fallback is the plain text the card reads as where its body cannot be drawn.
	Fallback string
	// Symbol is the name of an SF Symbol of the design system, empty for the default of the kind.
	Symbol string
	// Body is the content of the card.
	Body Body
	// Actions are the buttons of the card, whose click sends the agent a message.
	Actions []*hubloov1.CardAction
	// Assets are the files the card refers to, as Site.Asset returned them.
	Assets []*hubloov1.CardAsset
}

// Card returns the card d describes, without its id, tool, state or version. It fails unless the
// body of d sets exactly one kind, and with an error wrapping agenttools.ErrInvalidInput when the
// card weighs more than MaxCardBytes encoded, for the agent to show less in it.
func (d Draft) Card() (*hubloov1.Card, error) {
	c := &hubloov1.Card{
		Key:          d.Key,
		Title:        d.Title,
		FallbackText: d.Fallback,
		Symbol:       d.Symbol,
		Actions:      d.Actions,
		Assets:       d.Assets,
	}
	if err := d.Body.put(c); err != nil {
		return nil, err
	}
	// The error names sizes alone, never what the card holds.
	if size := proto.Size(c); size > MaxCardBytes {
		return nil, Invalid("the card weighs %d bytes, past %d: show less in it, or split it into several cards",
			size, MaxCardBytes)
	}
	return c, nil
}

// Body is the content of a card: the message of its kind, set in the one field named after it, as
// Body{Timeline: &hubloov1.TimelineCard{…}}. Draft.Card fails when none or several are set.
type Body struct {
	// Image is the body of the card of show_image: an image or a gallery.
	Image *hubloov1.ImageCard
	// Compare is the body of the card of compare_images: two images side by side.
	Compare *hubloov1.CompareCard
	// Recording is the body of the card of show_recording: a video.
	Recording *hubloov1.RecordingCard
	// FilePreview is the body of the card of preview_file: a PDF, an SVG or a font.
	FilePreview *hubloov1.FilePreviewCard
	// View is the body of the card of show_view: a view of the catalogue.
	View *hubloov1.ViewCard
	// Metrics is the body of the card of show_metrics: a few figures.
	Metrics *hubloov1.MetricsCard
	// Chart is the body of the card of show_chart: lines or bars.
	Chart *hubloov1.ChartCard
	// Table is the body of the card of show_table: rows and columns.
	Table *hubloov1.TableCard
	// Diagram is the body of the card of show_diagram: a diagram.
	Diagram *hubloov1.DiagramCard
	// CodeTour is the body of the card of code_tour: steps through code.
	CodeTour *hubloov1.CodeTourCard
	// Diff is the body of the card of show_diff: changes of the worksite.
	Diff *hubloov1.DiffCard
	// Timeline is the body of the card of show_timeline: events in the order they happened.
	Timeline *hubloov1.TimelineCard
	// Approval is the body of an ApprovalCard, which no kind of this service builds: the case stays in
	// the schema for the cards conversations hold, and Body keeps one field per case.
	Approval *hubloov1.ApprovalCard
	// Choice is the body of the card of ask_choice: options the user picks from.
	Choice *hubloov1.ChoiceCard
	// Form is the body of the card of ask_form: fields the user fills in.
	Form *hubloov1.FormCard
	// Annotation is the body of the card of annotate_image: an image the user marks up.
	Annotation *hubloov1.AnnotationCard
	// Deck is the body of the card of present: slides.
	Deck *hubloov1.DeckCard
	// Summary is the body of the card of complete_session: what the session did.
	Summary *hubloov1.SummaryCard
	// Open is the body of the card of open: things the app opens.
	Open *hubloov1.OpenCard
}

// put sets the body of c to the one field of b that is set.
func (b Body) put(c *hubloov1.Card) error {
	set := 0
	if b.Image != nil {
		c.Body, set = &hubloov1.Card_Image{Image: b.Image}, set+1
	}
	if b.Compare != nil {
		c.Body, set = &hubloov1.Card_Compare{Compare: b.Compare}, set+1
	}
	if b.Recording != nil {
		c.Body, set = &hubloov1.Card_Recording{Recording: b.Recording}, set+1
	}
	if b.FilePreview != nil {
		c.Body, set = &hubloov1.Card_FilePreview{FilePreview: b.FilePreview}, set+1
	}
	if b.View != nil {
		c.Body, set = &hubloov1.Card_View{View: b.View}, set+1
	}
	if b.Metrics != nil {
		c.Body, set = &hubloov1.Card_Metrics{Metrics: b.Metrics}, set+1
	}
	if b.Chart != nil {
		c.Body, set = &hubloov1.Card_Chart{Chart: b.Chart}, set+1
	}
	if b.Table != nil {
		c.Body, set = &hubloov1.Card_Table{Table: b.Table}, set+1
	}
	if b.Diagram != nil {
		c.Body, set = &hubloov1.Card_Diagram{Diagram: b.Diagram}, set+1
	}
	if b.CodeTour != nil {
		c.Body, set = &hubloov1.Card_CodeTour{CodeTour: b.CodeTour}, set+1
	}
	if b.Diff != nil {
		c.Body, set = &hubloov1.Card_Diff{Diff: b.Diff}, set+1
	}
	if b.Timeline != nil {
		c.Body, set = &hubloov1.Card_Timeline{Timeline: b.Timeline}, set+1
	}
	if b.Approval != nil {
		c.Body, set = &hubloov1.Card_Approval{Approval: b.Approval}, set+1
	}
	if b.Choice != nil {
		c.Body, set = &hubloov1.Card_Choice{Choice: b.Choice}, set+1
	}
	if b.Form != nil {
		c.Body, set = &hubloov1.Card_Form{Form: b.Form}, set+1
	}
	if b.Annotation != nil {
		c.Body, set = &hubloov1.Card_Annotation{Annotation: b.Annotation}, set+1
	}
	if b.Deck != nil {
		c.Body, set = &hubloov1.Card_Deck{Deck: b.Deck}, set+1
	}
	if b.Summary != nil {
		c.Body, set = &hubloov1.Card_Summary{Summary: b.Summary}, set+1
	}
	if b.Open != nil {
		c.Body, set = &hubloov1.Card_Open{Open: b.Open}, set+1
	}
	if set != 1 {
		return fmt.Errorf("the body of the card sets %d kinds, not one", set)
	}
	return nil
}

// FileChange is how one file of the worksite differs from the default branch of its origin.
type FileChange struct {
	// Path is the path of the file, relative to the worksite.
	Path string
	// Status is added, modified, deleted, renamed or untracked.
	Status string
	// Added and Removed count the lines added and removed.
	Added, Removed int
	// Diff is the unified diff of the file, empty for a binary file.
	Diff string
}

// Changes are the changes of the worksite, as Site.Diff returns them.
type Changes struct {
	// Files are the files that changed, in the order of their paths: 500 at most, those git tracks
	// before the untracked ones.
	Files []FileChange
	// Truncated tells that more files changed than Files holds: a card that shows the changes, or
	// counts them, says so.
	Truncated bool
}

// Site is what a Kind may read of the worksite of the session. Every path is relative to the
// worksite; one that leaves it, even through a symbolic link, fails with ErrOutsideSite. A path
// that names no regular file, missing or a folder, fails with an error wrapping
// agenttools.ErrInvalidInput, for the agent to fix its call.
//
// The limit of Read and Asset caps the size of the file, in bytes: a limit of zero or less means
// the cap of the base (MaxReadBytes for Read, MaxAssetBytes for Asset), and a positive limit lowers
// that cap, never raises it. A larger file fails with ErrAssetTooLarge.
type Site interface {
	// Read returns the content of the file at path, which the card embeds.
	Read(ctx context.Context, path string, limit int64) ([]byte, error)
	// Asset copies the file at path into the storage of the service and returns it, so that the
	// card shows the file as it is now: a new asset at every call, even of a file copied before. A
	// file that would take the assets of the session past MaxSessionAssetBytes also fails with
	// ErrAssetTooLarge; a media type the app does not draw fails with ErrUnsupportedMedia. An image
	// has its size as it shows, ImageSize.
	Asset(ctx context.Context, path string, limit int64) (*hubloov1.CardAsset, error)
	// Diff returns the changes of the worksite file by file, those at or under paths when some are
	// given: its commits since the default branch of its origin, and what is not committed. A
	// worksite that is a folder deep in its repository gives the changes under it alone; each names
	// its file relative to the worksite, while its unified diff names it from the root of the
	// repository, as git writes it. Past 500 files, it says the changes are Truncated.
	Diff(ctx context.Context, paths ...string) (Changes, error)
}

// Cards shows the cards of the tools, whatever their kind.
type Cards interface {
	// Site returns the worksite of the session of inv.
	Site(ctx context.Context, inv agenttools.Invocation) (Site, error)
	// Show shows the card of d in the session of inv, in place of the card of the same key when
	// there is one, and returns it.
	Show(ctx context.Context, inv agenttools.Invocation, d Draft) (*hubloov1.Card, error)
	// Ask shows the card of d in the session of inv and waits until it ends: answered, declined,
	// cancelled when ctx ends or the agent stops, or lost. Every end returns the card in its final
	// state and a nil error, with its answer, whose comment holds the reason of a decline. An
	// error comes without a card when the card could not be shown, and with it, as it ended, when
	// it was shown but its end could not be stored. check runs on every answer but one the user
	// typed, before it ends the card: an answer it refuses is refused to the user, and the card
	// keeps waiting.
	Ask(ctx context.Context, inv agenttools.Invocation, d Draft, check func(*hubloov1.CardAnswer) error) (*hubloov1.Card, error)
	// Discard deletes the assets of the session of inv that a call of a tool copied for a card it
	// did not show, and their bytes once no asset of the user holds them. It runs as the call ends,
	// whatever its context: a failure is logged, and the assets stay counted against the session.
	Discard(ctx context.Context, inv agenttools.Invocation, assetIDs []string)
}
