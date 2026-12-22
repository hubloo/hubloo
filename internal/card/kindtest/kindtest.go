// Package kindtest is the contract every kind of card passes: its tool is one the agent can find
// and call, its valid input makes a card the app can draw, and its invalid inputs are refused in
// words the agent reads. A kind's test calls Show, or Ask for a kind that asks the user.
package kindtest

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// toolName is what the agents accept as the name of a tool.
var toolName = regexp.MustCompile(`^[a-z_]{1,64}$`)

// Case is what a kind's test gives Show.
type Case[In any] struct {
	// Valid is an input the kind accepts, in JSON.
	Valid json.RawMessage
	// Invalid are inputs the kind refuses, each in JSON.
	Invalid []json.RawMessage
	// Body tells whether the draft of Valid holds the body the kind exists for.
	Body func(card.Draft) bool
	// Site is the worksite the kind reads, nil for one without files.
	Site *FakeSite
}

// AskCase is what a kind's test gives Ask: the Case of the kind, and two answers.
type AskCase[In any] struct {
	Case[In]
	// Answer is an answer the card accepts.
	Answer *hubloov1.CardAnswer
	// Wrong is an answer the card refuses, such as one of another kind.
	Wrong *hubloov1.CardAnswer
}

// Show fails t unless k keeps the contract of a kind of card that shows.
func Show[In any](t *testing.T, k card.Kind[In], c Case[In]) {
	t.Helper()
	CheckShow(t, k, c)
}

// Ask fails t unless k keeps the contract of a kind of card that asks the user. Taking a
// card.Asking makes a Reply of the wrong signature a compile error in the test of the kind.
func Ask[In any](t *testing.T, k card.Asking[In], c AskCase[In]) {
	t.Helper()
	CheckAsk(t, k, c)
}

// CheckShow is Show reporting to tb, so that a test can watch it fail.
func CheckShow[In any](tb testing.TB, k card.Kind[In], c Case[In]) {
	tb.Helper()
	check(tb, k, c, nil)
}

// CheckAsk is Ask reporting to tb, so that a test can watch it fail.
func CheckAsk[In any](tb testing.TB, k card.Asking[In], c AskCase[In]) {
	tb.Helper()
	if c.Answer == nil {
		tb.Fatalf("the AskCase gives no Answer, an answer the card accepts")
	}
	if c.Wrong == nil {
		tb.Fatalf("the AskCase gives no Wrong answer, one the card refuses")
	}
	drafts := check(tb, k, c.Case, c.Answer)

	tool := card.AsTool[In](k, &fakeCards{site: &FakeSite{}})
	if w, ok := tool.(agenttools.Waiting); !ok || !w.WaitsForUser() {
		tb.Errorf("the tool of the asking kind does not wait for the user")
	}
	drafted, err := drafts[0].Card()
	if err != nil {
		tb.Fatalf("the draft of the valid input is not a card: %v", err)
	}
	text, err := k.Reply(tb.Context(), drafted, c.Answer)
	if err != nil {
		tb.Errorf("Reply refuses the Answer of the case: %v", err)
	}
	if err == nil && strings.TrimSpace(text) == "" {
		tb.Errorf("Reply to the Answer gives the agent an empty text")
	}
	if _, err := k.Reply(tb.Context(), drafted, c.Wrong); err == nil {
		tb.Errorf("Reply accepts the Wrong answer of the case")
	}
}

// check runs the contract every kind keeps, answering its question with answer when it asks, and
// returns the drafts the valid input made.
func check[In any](tb testing.TB, k card.Kind[In], c Case[In], answer *hubloov1.CardAnswer) []card.Draft {
	tb.Helper()
	if len(c.Valid) == 0 {
		tb.Fatalf("the Case gives no Valid input")
	}
	if c.Body == nil {
		tb.Fatalf("the Case gives no Body check, which tells the draft holds the body of the kind")
	}
	site := c.Site
	if site == nil {
		site = &FakeSite{}
	}
	cards := &fakeCards{site: site, answer: answer}
	tool := card.AsTool(k, cards)

	if !toolName.MatchString(tool.Name()) {
		tb.Errorf("the tool name %q does not match %s", tool.Name(), toolName)
	}
	if !strings.Contains(strings.ToLower(tool.Description()), "card") {
		tb.Errorf("the tool description does not contain the word card, which the agent searches its tools for")
	}
	if registry, err := agenttools.NewRegistryOf(tool); err != nil {
		tb.Errorf("the registry refuses the tool: %v", err)
	} else if _, err := agenttools.Definitions(registry.Tools(hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED)); err != nil {
		tb.Errorf("the input schema is not the schema of an object: %v", err)
	}

	if _, err := tool.Call(tb.Context(), invocation(c.Valid)); err != nil {
		tb.Fatalf("the Valid input is refused: %v", err)
	}
	drafts := slices.Clone(cards.drafts)
	if len(drafts) != 1 {
		tb.Fatalf("the Valid input shows %d cards, not one", len(drafts))
	}
	d := drafts[0]
	if d.Title == "" {
		tb.Errorf("the draft of the Valid input has an empty title")
	}
	if d.Fallback == "" {
		tb.Errorf("the draft of the Valid input has an empty fallback text")
	}
	if !c.Body(d) {
		tb.Errorf("the body of the draft of the Valid input fails the Body check of the case")
	}
	held := site.Assets()
	for _, a := range d.Assets {
		if !slices.Contains(held, a.GetAssetId()) {
			tb.Errorf("the asset %s of the card of the Valid input is not one the site holds", a.GetAssetId())
		}
	}

	for i, in := range c.Invalid {
		before := len(site.Assets())
		_, err := tool.Call(tb.Context(), invocation(in))
		switch {
		case err == nil:
			tb.Errorf("the Invalid input %d is accepted: %s", i, in)
		case !errors.Is(err, agenttools.ErrInvalidInput):
			tb.Errorf("the Invalid input %d fails without wrapping agenttools.ErrInvalidInput: %v", i, err)
		}
		if left := len(site.Assets()) - before; left > 0 {
			tb.Errorf("the Invalid input %d leaves %d assets copied: a kind copies through the Site it is given alone, "+
				"whose copies a card refused discards", i, left)
		}
	}
	return drafts
}

func invocation(input json.RawMessage) agenttools.Invocation {
	return agenttools.Invocation{UserID: "usr_kindtest", SessionID: "ses_kindtest", Input: input}
}

// fakeCards records the drafts of the tool, and ends every question as answered with answer, or as
// cancelled without one. It discards the assets of a call that shows no card from its site.
type fakeCards struct {
	site   *FakeSite
	answer *hubloov1.CardAnswer
	drafts []card.Draft
}

func (f *fakeCards) Site(context.Context, agenttools.Invocation) (card.Site, error) {
	return f.site, nil
}

func (f *fakeCards) Show(_ context.Context, _ agenttools.Invocation, d card.Draft) (*hubloov1.Card, error) {
	f.drafts = append(f.drafts, d)
	c, err := d.Card()
	if err != nil {
		return nil, err
	}
	c.State = hubloov1.CardState_CARD_STATE_SHOWN
	return c, nil
}

func (f *fakeCards) Ask(
	_ context.Context, _ agenttools.Invocation, d card.Draft, check func(*hubloov1.CardAnswer) error,
) (*hubloov1.Card, error) {
	f.drafts = append(f.drafts, d)
	c, err := d.Card()
	if err != nil {
		return nil, err
	}
	if f.answer == nil {
		c.State = hubloov1.CardState_CARD_STATE_CANCELLED
		return c, nil
	}
	if _, typed := f.answer.GetAnswer().(*hubloov1.CardAnswer_Text); !typed {
		if err := check(f.answer); err != nil {
			return nil, err
		}
	}
	c.State, c.Answer = hubloov1.CardState_CARD_STATE_ANSWERED, f.answer
	return c, nil
}

func (f *fakeCards) Discard(_ context.Context, _ agenttools.Invocation, assetIDs []string) {
	f.site.discard(assetIDs)
}

// FakeSite is a card.Site over files in memory, which follows the contract of the interface as the
// site of the service does: a missing file is an input error, Diff takes the changes at or under
// its paths, an asset of an image it decodes (PNG, JPEG, GIF, WebP) has its size in pixels as it
// shows (card.ImageSize), and the assets it copies stay until the tool of a call that shows no
// card discards them.
type FakeSite struct {
	// Files are the files of the worksite by path, relative to it.
	Files map[string][]byte
	// Changes are the changes Diff returns.
	Changes []card.FileChange
	// Truncated tells that more files changed than Changes holds, as Diff returns it.
	Truncated bool

	// held are the ids of the assets the site holds, in the order it copied them.
	held []string
}

// heldMu guards the assets of every FakeSite: the tests of a kind embed a FakeSite by value in
// sites of their own, which a lock of its own would forbid.
var heldMu sync.Mutex

var _ card.Site = (*FakeSite)(nil)

// mediaTypes are the media types the app draws, by file extension.
var mediaTypes = map[string]string{
	".png":   "image/png",
	".jpg":   "image/jpeg",
	".jpeg":  "image/jpeg",
	".heic":  "image/heic",
	".gif":   "image/gif",
	".webp":  "image/webp",
	".svg":   "image/svg+xml",
	".pdf":   "application/pdf",
	".mp4":   "video/mp4",
	".mov":   "video/quicktime",
	".ttf":   "font/ttf",
	".otf":   "font/otf",
	".woff2": "font/woff2",
}

// Read returns the content of the file at p, at most limit bytes, or MaxReadBytes.
func (s *FakeSite) Read(_ context.Context, p string, limit int64) ([]byte, error) {
	return s.file(p, limit, card.MaxReadBytes)
}

// Asset returns the file at p as an asset, at most limit bytes, or MaxAssetBytes.
func (s *FakeSite) Asset(_ context.Context, p string, limit int64) (*hubloov1.CardAsset, error) {
	data, err := s.file(p, limit, card.MaxAssetBytes)
	if err != nil {
		return nil, err
	}
	media, ok := mediaTypes[strings.ToLower(path.Ext(p))]
	if !ok {
		return nil, fmt.Errorf("asset %s: %w", p, card.ErrUnsupportedMedia)
	}
	assetID, err := id.New("ast")
	if err != nil {
		return nil, err
	}
	a := &hubloov1.CardAsset{AssetId: assetID, MediaType: media, SizeBytes: int64(len(data)), Name: path.Base(p)}
	a.Width, a.Height = card.ImageSize(data)
	heldMu.Lock()
	defer heldMu.Unlock()
	s.held = append(s.held, assetID)
	return a, nil
}

// Assets returns the ids of the assets the site holds, in the order it copied them.
func (s *FakeSite) Assets() []string {
	heldMu.Lock()
	defer heldMu.Unlock()
	return slices.Clone(s.held)
}

// discard lets go of the assets of assetIDs, as the service deletes them.
func (s *FakeSite) discard(assetIDs []string) {
	heldMu.Lock()
	defer heldMu.Unlock()
	s.held = slices.DeleteFunc(s.held, func(id string) bool { return slices.Contains(assetIDs, id) })
}

// Diff returns the Changes of the site, those at or under paths when some are given, and whether
// they are Truncated.
func (s *FakeSite) Diff(_ context.Context, paths ...string) (card.Changes, error) {
	for _, p := range paths {
		if outside(p) {
			return card.Changes{}, fmt.Errorf("path %s: %w", p, card.ErrOutsideSite)
		}
	}
	changes := card.Changes{Truncated: s.Truncated}
	for _, c := range s.Changes {
		if len(paths) == 0 || slices.ContainsFunc(paths, func(p string) bool { return under(c.Path, p) }) {
			changes.Files = append(changes.Files, c)
		}
	}
	return changes, nil
}

// outside tells whether p leaves the site, read as it is written.
func outside(p string) bool {
	return !filepath.IsLocal(p)
}

// under tells whether the file at name is the one p names, or lies in the folder p names.
func under(name, p string) bool {
	p = path.Clean(filepath.ToSlash(p))
	return p == "." || name == p || strings.HasPrefix(name, p+"/")
}

// file returns the bytes at p, refusing a path outside the site, an unknown one and a file larger
// than the cap, which limit lowers when it is positive.
func (s *FakeSite) file(p string, limit, ceiling int64) ([]byte, error) {
	if outside(p) {
		return nil, fmt.Errorf("path %s: %w", p, card.ErrOutsideSite)
	}
	data, ok := s.Files[path.Clean(p)]
	if !ok {
		return nil, fmt.Errorf("%w: no file %q in the worksite", agenttools.ErrInvalidInput, p)
	}
	if limit > 0 && limit < ceiling {
		ceiling = limit
	}
	if int64(len(data)) > ceiling {
		return nil, fmt.Errorf("path %s holds %d bytes, over %d: %w", p, len(data), ceiling, card.ErrAssetTooLarge)
	}
	return data, nil
}

// JPEG returns a JPEG of width by height stored pixels whose EXIF data gives the orientation, as a
// camera writes a photo it took turned; none for an orientation of 0.
func JPEG(tb testing.TB, width, height int, orientation uint16) []byte {
	tb.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewGray(image.Rect(0, 0, width, height)), nil); err != nil {
		tb.Fatalf("encode a JPEG: %v", err)
	}
	data := buf.Bytes()
	if orientation == 0 {
		return data
	}
	// A TIFF structure in big-endian order whose first directory holds the orientation alone.
	tiff := []byte("MM\x00*\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00")
	binary.BigEndian.PutUint16(tiff[18:], orientation)
	// The APP1 marker, then the length of the segment: its own two bytes, the EXIF header and tiff.
	segment := []byte{0xFF, 0xE1, 0x00, 0x22, 'E', 'x', 'i', 'f', 0x00, 0x00}
	return slices.Concat(data[:2], segment, tiff, data[2:])
}
