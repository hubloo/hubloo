package filepreview

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// worksite returns a site holding a file of each kind the card previews, and images it does not.
func worksite() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{
		"out/report.pdf":      []byte("%PDF-1.7\n"),
		"out/REPORT.PDF":      []byte("%PDF-1.7\n"),
		"icons/logo.svg":      []byte(`<svg xmlns="http://www.w3.org/2000/svg"/>`),
		"fonts/Lora.ttf":      []byte("\x00\x01\x00\x00"),
		"fonts/Lora.otf":      []byte("OTTO"),
		"fonts/Lora.woff2":    []byte("wOF2"),
		"shots/home.png":      []byte("\x89PNG\r\n\x1a\n"),
		"notes/changelog.txt": []byte("notes"),
	}}
}

// withPath returns the JSON of an input whose path is path, with the fields of rest after it.
func withPath(path, rest string) json.RawMessage {
	return json.RawMessage(`{"path":"` + path + `"` + rest + `}`)
}

func TestTheFilePreviewKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: withPath("out/report.pdf", `,"title":"Quarterly report","page":3`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"title":"Quarterly report"}`),
			withPath("  ", ""),
			withPath(strings.Repeat("a", 1021)+".pdf", ""),
			withPath("shots/home.png", ""),
			withPath("notes/changelog.txt", ""),
			withPath("out", ""),
			withPath("../report.pdf", ""),
			withPath("out/report.pdf", `,"title":"`+strings.Repeat("a", 121)+`"`),
			withPath("out/report.pdf", `,"page":-1`),
			withPath("out/report.pdf", `,"page":10001`),
			withPath("out/report.pdf", `,"page":4294967296`),
			withPath("out/report.pdf", `,"page":"3"`),
			withPath("icons/logo.svg", ""),
			withPath("fonts/Lora.ttf", `,"page":2`),
			withPath("out/report.pdf", `,"zoom":2`),
		},
		Body: func(d card.Draft) bool {
			body := d.Body.FilePreview
			return body != nil && body.GetPath() == "out/report.pdf" && body.GetPage() == 3 &&
				len(d.Assets) == 1 && body.GetAssetId() == d.Assets[0].GetAssetId() && body.GetAssetId() != ""
		},
		Site: worksite(),
	})
}

func TestNewMakesTheToolThatShowsTheCard(t *testing.T) {
	tool := New(nil)

	assert.Equal(t, "preview_file", tool.Name())
	_, waits := tool.(agenttools.Waiting)
	assert.False(t, waits, "the card shows a file and asks nothing")
}

func TestTheCardIsNamedAfterThePathWithoutATitle(t *testing.T) {
	d, err := kind{}.Build(t.Context(), worksite(), input{Path: " out/report.pdf ", Page: 3})

	require.NoError(t, err)
	assert.Equal(t, "out/report.pdf", d.Title)
	assert.Equal(t, "out/report.pdf, page 3", d.Fallback)
	assert.Equal(t, "doc.richtext", d.Symbol)
	assert.Equal(t, "out/report.pdf", d.Body.FilePreview.GetPath())
}

func TestTheTitleOfTheAgentIsStoredTrimmed(t *testing.T) {
	d, err := kind{}.Build(t.Context(), worksite(), input{Path: "fonts/Lora.otf", Title: "  The new face  "})

	require.NoError(t, err)
	assert.Equal(t, "The new face", d.Title)
	assert.Equal(t, "fonts/Lora.otf", d.Fallback, "the fallback names the file the title may not")
	assert.Zero(t, d.Body.FilePreview.GetPage())
}

func TestEveryKindOfFileIsPreviewed(t *testing.T) {
	for path, media := range map[string]string{
		"out/report.pdf":   "application/pdf",
		"out/REPORT.PDF":   "application/pdf",
		"fonts/Lora.ttf":   "font/ttf",
		"fonts/Lora.otf":   "font/otf",
		"fonts/Lora.woff2": "font/woff2",
	} {
		t.Run(path, func(t *testing.T) {
			d, err := kind{}.Build(t.Context(), worksite(), input{Path: path})

			require.NoError(t, err)
			require.Len(t, d.Assets, 1)
			assert.Equal(t, media, d.Assets[0].GetMediaType())
			assert.Equal(t, d.Assets[0].GetAssetId(), d.Body.FilePreview.GetAssetId())
		})
	}
}

func TestAFileWhoseContentIsNotTheKindItsNameSaysIsRefused(t *testing.T) {
	for name, c := range map[string]struct {
		media string
		page  int32
	}{
		"an image named as a PDF":   {media: "image/png"},
		"an SVG named as a PDF":     {media: "image/svg+xml"},
		"a page of a font in a PDF": {media: "font/ttf", page: 2},
	} {
		t.Run(name, func(t *testing.T) {
			site := &sniffingSite{FakeSite: worksite(), media: c.media}

			_, err := kind{}.Build(t.Context(), site, input{Path: "out/report.pdf", Page: c.page})

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.Contains(t, err.Error(), c.media)
		})
	}
}

func TestAFontNamedAsAnotherFontIsPreviewed(t *testing.T) {
	site := &sniffingSite{FakeSite: worksite(), media: "font/otf"}

	d, err := kind{}.Build(t.Context(), site, input{Path: "fonts/Lora.ttf"})

	require.NoError(t, err)
	assert.Equal(t, "font/otf", d.Assets[0].GetMediaType())
}

func TestTheErrorOfTheSiteReachesTheTool(t *testing.T) {
	_, err := kind{}.Build(t.Context(), worksite(), input{Path: "out/missing.pdf"})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "out/missing.pdf", "the agent reads which file is missing")
}

// sniffingSite is a site whose assets hold the media type media, as the site tells a file by its
// content rather than its name.
type sniffingSite struct {
	*kindtest.FakeSite
	media string
}

func (s *sniffingSite) Asset(ctx context.Context, path string, limit int64) (*hubloov1.CardAsset, error) {
	a, err := s.FakeSite.Asset(ctx, path, limit)
	if err != nil {
		return nil, err
	}
	a.MediaType = s.media
	return a, nil
}
