package compare

import (
	"bytes"
	"encoding/json"
	goimage "image"
	"image/png"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
)

// pngOf returns a PNG of width by height pixels.
func pngOf(t *testing.T, width, height int) []byte {
	t.Helper()
	var out bytes.Buffer
	require.NoError(t, png.Encode(&out, goimage.NewGray(goimage.Rect(0, 0, width, height))))
	return out.Bytes()
}

// files returns the files of a worksite: two screenshots of the same size, one a pixel wider, a
// PNG whose size cannot be read, an SVG and a PDF.
func files(t *testing.T) map[string][]byte {
	t.Helper()
	return map[string][]byte{
		"shots/login-main.png": pngOf(t, 128, 80),
		"shots/login-fix.png":  pngOf(t, 128, 80),
		"shots/login-wide.png": pngOf(t, 129, 80),
		"shots/broken.png":     []byte("no header"),
		"shots/logo.svg":       []byte("<svg/>"),
		"shots/report.pdf":     []byte("%PDF"),
	}
}

// valid is an input the kind accepts.
func valid() input {
	return input{
		Title:  "Login button aligned",
		Before: image{Path: "shots/login-main.png"},
		After:  image{Path: "shots/login-fix.png"},
	}
}

// build builds the card of in on a site of the files.
func build(t *testing.T, in input) (card.Draft, error) {
	t.Helper()
	return kind{}.Build(t.Context(), &kindtest.FakeSite{Files: files(t)}, in)
}

// withSides returns the JSON of a comparison of the two sides given.
func withSides(before, after string) json.RawMessage {
	return json.RawMessage(`{"title":"Login","before":` + before + `,"after":` + after + `}`)
}

func TestTheCompareKeepsTheContractOfAKind(t *testing.T) {
	main, fix := `{"path":"shots/login-main.png"}`, `{"path":"shots/login-fix.png"}`
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"Login button aligned",` +
			`"before":{"path":"shots/login-main.png","label":"main"},` +
			`"after":{"path":"shots/login-fix.png","label":"fix/login"},` +
			`"caption":"The button lines up with the fields."}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"before":` + main + `,"after":` + fix + `}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","before":` + main + `,"after":` + fix + `}`),
			json.RawMessage(`{"title":"Login","after":` + fix + `}`),
			json.RawMessage(`{"title":"Login","before":` + main + `}`),
			withSides(`{"label":"main"}`, fix),
			withSides(main, `{"path":"  "}`),
			withSides(`{"path":"`+strings.Repeat("a", 1025)+`"}`, fix),
			withSides(`{"path":"shots/login-main.png","label":"`+strings.Repeat("a", 41)+`"}`, fix),
			withSides(main, `{"path":"shots/login-fix.png","label":"`+strings.Repeat("a", 41)+`"}`),
			withSides(main, `{"path":"./shots/../shots/login-main.png"}`),
			withSides(`{"path":"../outside.png"}`, fix),
			withSides(main, `{"path":"/etc/passwd"}`),
			withSides(main, `{"path":"shots/missing.png"}`),
			withSides(main, `{"path":"shots/logo.svg"}`),
			withSides(`{"path":"shots/report.pdf"}`, fix),
			withSides(main, `{"path":"shots/login-wide.png"}`),
			withSides(main, `{"path":"shots/login-fix.png","color":"red"}`),
			json.RawMessage(`{"title":"Login","before":` + main + `,"after":` + fix +
				`,"caption":"` + strings.Repeat("a", 301) + `"}`),
			json.RawMessage(`{"title":"Login","before":` + main + `,"after":` + fix + `,"mode":"slider"}`),
		},
		Body: func(d card.Draft) bool {
			c := d.Body.Compare
			return c != nil && c.GetBefore().GetAssetId() != "" && c.GetAfter().GetAssetId() != "" && len(d.Assets) == 2
		},
		Site: &kindtest.FakeSite{Files: files(t)},
	})
}

func TestTheBodyPointsAtTheAssetsOfBothImagesInOrder(t *testing.T) {
	in := valid()
	in.Before.Label, in.After.Label, in.Caption = " main ", " fix/login ", "  The button lines up.  "

	d, err := build(t, in)

	require.NoError(t, err)
	require.Len(t, d.Assets, 2)
	c := d.Body.Compare
	assert.Equal(t, d.Assets[0].GetAssetId(), c.GetBefore().GetAssetId())
	assert.Equal(t, d.Assets[1].GetAssetId(), c.GetAfter().GetAssetId())
	assert.Equal(t, "login-main.png", d.Assets[0].GetName())
	assert.Equal(t, "login-fix.png", d.Assets[1].GetName())
	assert.Equal(t, "main", c.GetBefore().GetLabel())
	assert.Equal(t, "fix/login", c.GetAfter().GetLabel())
	assert.Equal(t, "The button lines up.", c.GetCaption())
	assert.Equal(t, "square.split.2x1", d.Symbol)
}

func TestTheFallbackNamesBothImagesAndTheCaption(t *testing.T) {
	in := valid()
	in.Before.Label, in.Caption = "main", "The button lines up."

	d, err := build(t, in)

	require.NoError(t, err)
	assert.Equal(t, "Login button aligned", d.Title)
	assert.Equal(t, "Before (main): shots/login-main.png\nAfter: shots/login-fix.png\nThe button lines up.", d.Fallback)
}

func TestImagesOfTheSameSizeAreCompared(t *testing.T) {
	d, err := build(t, valid())

	require.NoError(t, err)
	assert.Equal(t, int32(128), d.Assets[0].GetWidth())
	assert.Equal(t, int32(80), d.Assets[1].GetHeight())
}

func TestImagesOfDifferentSizesAreRefusedWithBothSizes(t *testing.T) {
	in := valid()
	in.After.Path = "shots/login-wide.png"

	_, err := build(t, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "before is 128×80 pixels, after 129×80")
}

func TestAnImageWhoseSizeTheServiceCannotReadIsCompared(t *testing.T) {
	in := valid()
	in.After.Path = "shots/broken.png"

	d, err := build(t, in)

	require.NoError(t, err)
	assert.Zero(t, d.Assets[1].GetWidth())
}

func TestAnErrorOfTheSiteNamesTheSide(t *testing.T) {
	in := valid()
	in.After.Path = "shots/missing.png"

	_, err := build(t, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), `after image "shots/missing.png"`)
}
