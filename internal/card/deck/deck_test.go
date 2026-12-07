package deck

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// slides returns the JSON of n valid slides.
func slides(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`{"markdown":"# Slide %d"}`, i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

// withSlide returns the JSON of a deck holding the one slide given.
func withSlide(slide string) json.RawMessage {
	return json.RawMessage(`{"title":"Review","slides":[` + slide + `]}`)
}

// site holds the images the tests show, and a file that is no image.
func site() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{
		"shots/marker.png": []byte("png"),
		"shots/after.jpg":  []byte("jpg"),
		"shots/icon.svg":   []byte("<svg/>"),
		"notes.txt":        []byte("text"),
	}}
}

func TestTheDeckKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"Compact at rest","slides":[` +
			`{"layout":"title","markdown":"# Compact at rest\nFor tomorrow's meeting"},` +
			`{"layout":"two_columns","markdown":"## The problem\n- The cache expires","aside":"Compact at 4:30",` +
			`"notes":"Say why it matters."},` +
			`{"layout":"figures","markdown":"## The result","figures":[{"value":"−62 %","label":"response time"}]},` +
			`{"layout":"image","markdown":"## The marker","image":"shots/marker.png"},` +
			`{"markdown":"## Next\nMeasure it in production"}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"slides":` + slides(1) + `}`),
			json.RawMessage(`{"title":"Review","slides":[]}`),
			json.RawMessage(`{"title":"Review","slides":` + slides(31) + `}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","slides":` + slides(1) + `}`),
			json.RawMessage(`{"title":"Review","slides":` + slides(1) + `,"theme":"dark"}`),
			withSlide(`{"layout":"poster","markdown":"x"}`),
			withSlide(`{"markdown":"  "}`),
			withSlide(`{"layout":"title"}`),
			withSlide(`{"markdown":"` + strings.Repeat("a", 1001) + `"}`),
			withSlide(`{"markdown":"x","notes":"` + strings.Repeat("a", 2001) + `"}`),
			withSlide(`{"markdown":"x","aside":"y"}`),
			withSlide(`{"layout":"two_columns","markdown":"x"}`),
			withSlide(`{"layout":"two_columns","markdown":"x","aside":"y","image":"shots/marker.png"}`),
			withSlide(`{"layout":"two_columns","markdown":"x","aside":"` + strings.Repeat("a", 1001) + `"}`),
			withSlide(`{"markdown":"x","figures":[{"value":"1","label":"one"}]}`),
			withSlide(`{"layout":"figures","markdown":"x"}`),
			withSlide(`{"layout":"figures","figures":[` + strings.Repeat(`{"value":"1","label":"a"},`, 3) +
				`{"value":"1","label":"a"}]}`),
			withSlide(`{"layout":"figures","figures":[{"value":"` + strings.Repeat("9", 17) + `","label":"a"}]}`),
			withSlide(`{"layout":"figures","figures":[{"value":"1"}]}`),
			withSlide(`{"layout":"figures","figures":[{"value":" ","label":"a"}]}`),
			withSlide(`{"markdown":"x","image":"shots/marker.png"}`),
			withSlide(`{"layout":"image"}`),
			withSlide(`{"layout":"image","image":"notes.txt"}`),
			withSlide(`{"layout":"image","image":"shots/icon.svg"}`),
			withSlide(`{"layout":"image","image":"../outside.png"}`),
			withSlide(`{"layout":"image","image":"shots/marker.png","caption":"x"}`),
		},
		Body: func(d card.Draft) bool { return d.Body.Deck != nil && len(d.Body.Deck.GetSlides()) == 5 },
		Site: site(),
	})
}

func TestTheFallbackListsTheHeadlinesOfTheSlides(t *testing.T) {
	in := input{Title: "Review", Slides: []slide{
		{Layout: "title", Markdown: "# Compact at rest\nFor tomorrow"},
		{Markdown: "\n\n- **Bold** first point\n- second"},
		{Layout: "figures", Figures: []figure{{Value: "−62 %", Label: "response time"}, {Value: "1 284", Label: "tests"}}},
		{Layout: "image", Image: "shots/marker.png"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	assert.Equal(t, "Review", d.Title)
	assert.Equal(t, "1. Compact at rest\n2. **Bold** first point\n3. −62 % response time, 1 284 tests\n4. marker.png",
		d.Fallback)
	assert.Equal(t, "play.rectangle", d.Symbol)
}

func TestTheFallbackCutsALongHeadline(t *testing.T) {
	in := input{Title: "Review", Slides: []slide{{Markdown: "# " + strings.Repeat("é", 300)}}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	assert.Equal(t, "1. "+strings.Repeat("é", 120), d.Fallback)
}

func TestASlideWithoutLayoutIsContent(t *testing.T) {
	in := input{Title: "Review", Slides: []slide{{Markdown: "## Next"}}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	assert.Equal(t, hubloov1.DeckLayout_DECK_LAYOUT_CONTENT, d.Body.Deck.GetSlides()[0].GetLayout())
}

func TestTheLayoutOfASlideIsStoredAsNamed(t *testing.T) {
	for name, tt := range map[string]struct {
		slide slide
		want  hubloov1.DeckLayout
	}{
		"title":       {slide{Markdown: "# x"}, hubloov1.DeckLayout_DECK_LAYOUT_TITLE},
		"content":     {slide{Markdown: "x"}, hubloov1.DeckLayout_DECK_LAYOUT_CONTENT},
		"two_columns": {slide{Markdown: "x", Aside: "y"}, hubloov1.DeckLayout_DECK_LAYOUT_TWO_COLUMNS},
		"figures":     {slide{Figures: []figure{{Value: "1", Label: "a"}}}, hubloov1.DeckLayout_DECK_LAYOUT_FIGURES},
		"image":       {slide{Image: "shots/marker.png"}, hubloov1.DeckLayout_DECK_LAYOUT_IMAGE},
	} {
		t.Run(name, func(t *testing.T) {
			tt.slide.Layout = name
			in := input{Title: "Review", Slides: []slide{tt.slide}}

			d, err := kind{}.Build(t.Context(), site(), in)

			require.NoError(t, err)
			assert.Equal(t, tt.want, d.Body.Deck.GetSlides()[0].GetLayout())
		})
	}
}

func TestTheTextsOfASlideAreStoredTrimmed(t *testing.T) {
	in := input{Title: "Review", Slides: []slide{
		{Layout: "two_columns", Markdown: "  ## Left  \n", Aside: "\n right ", Notes: "  Say it.  "},
		{Layout: "figures", Figures: []figure{{Value: " −62 % ", Label: " response time "}}},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	s := d.Body.Deck.GetSlides()
	assert.Equal(t, "## Left", s[0].GetMarkdown())
	assert.Equal(t, "right", s[0].GetAside())
	assert.Equal(t, "Say it.", s[0].GetNotes())
	require.Len(t, s[1].GetFigures(), 1)
	assert.Equal(t, "−62 %", s[1].GetFigures()[0].GetValue())
	assert.Equal(t, "response time", s[1].GetFigures()[0].GetLabel())
}

func TestTheImagesOfTheSlidesAreCopiedOnceEach(t *testing.T) {
	in := input{Title: "Review", Slides: []slide{
		{Layout: "image", Image: "shots/marker.png"},
		{Layout: "two_columns", Markdown: "Before", Image: "shots/after.jpg"},
		{Layout: "image", Markdown: "Again", Image: "./shots/marker.png"},
		{Markdown: "No image"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	require.Len(t, d.Assets, 2)
	assert.Equal(t, "marker.png", d.Assets[0].GetName())
	assert.Equal(t, "after.jpg", d.Assets[1].GetName())
	s := d.Body.Deck.GetSlides()
	assert.Equal(t, d.Assets[0].GetAssetId(), s[0].GetImageAssetId())
	assert.Equal(t, d.Assets[1].GetAssetId(), s[1].GetImageAssetId())
	assert.Equal(t, d.Assets[0].GetAssetId(), s[2].GetImageAssetId())
	assert.Empty(t, s[3].GetImageAssetId())
}

func TestAnImageOfAnotherMediaIsRefused(t *testing.T) {
	// A file named as an image whose content the site tells as another media.
	in := input{Title: "Review", Slides: []slide{{Layout: "image", Image: "shots/clip.png"}}}
	s := site()
	s.Files["shots/clip.png"] = []byte("png")
	refusing := &mediaSite{FakeSite: s, media: "video/mp4"}

	_, err := kind{}.Build(t.Context(), refusing, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "slide 1")
	assert.Contains(t, err.Error(), "video/mp4")
}

func TestAMissingImageNamesItsSlide(t *testing.T) {
	in := input{Title: "Review", Slides: []slide{
		{Layout: "image", Image: "shots/marker.png"},
		{Layout: "image", Image: "shots/gone.png"},
	}}

	_, err := kind{}.Build(t.Context(), site(), in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "slide 2")
}

func TestATextRefusedCopiesNoImage(t *testing.T) {
	in := input{Title: "Review", Slides: []slide{
		{Layout: "image", Image: "shots/marker.png"},
		{Layout: "poster", Markdown: "x"},
	}}
	counting := &mediaSite{FakeSite: site()}

	_, err := kind{}.Build(t.Context(), counting, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "slide 2")
	assert.Zero(t, counting.copies)
}

// mediaSite is a FakeSite that counts its copies, and tells every asset as media when it is set.
type mediaSite struct {
	*kindtest.FakeSite
	media  string
	copies int
}

func (s *mediaSite) Asset(ctx context.Context, p string, limit int64) (*hubloov1.CardAsset, error) {
	s.copies++
	a, err := s.FakeSite.Asset(ctx, p, limit)
	if err != nil {
		return nil, err
	}
	if s.media != "" {
		a.MediaType = s.media
	}
	return a, nil
}
