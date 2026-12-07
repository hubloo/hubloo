package image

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

// worksite returns a site holding the files of the tests.
func worksite() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{
		"shots/login.png":   []byte("png"),
		"shots/signup.JPG":  []byte("jpeg"),
		"shots/icon.svg":    []byte("<svg/>"),
		"shots/notes.txt":   []byte("text"),
		"shots/manual.pdf":  []byte("pdf"),
		"shots/capture.mov": []byte("mov"),
	}}
}

// images returns the JSON of n images of the worksite.
func images(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = `{"path":"shots/login.png"}`
	}
	return "[" + strings.Join(items, ",") + "]"
}

// withImage returns the JSON of a card holding the one image given.
func withImage(image string) json.RawMessage {
	return json.RawMessage(`{"title":"Login","images":[` + image + `]}`)
}

func TestTheImageKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"The sign-up screens","images":[` +
			`{"path":"shots/login.png","caption":"Login"},{"path":"shots/signup.JPG"}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"images":` + images(1) + `}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","images":` + images(1) + `}`),
			json.RawMessage(`{"title":"Login","images":[]}`),
			json.RawMessage(`{"title":"Login","images":` + images(13) + `}`),
			withImage(`{"caption":"Login"}`),
			withImage(`{"path":"  "}`),
			withImage(`{"path":"` + strings.Repeat("a", 1021) + `.png"}`),
			withImage(`{"path":"shots/notes.txt"}`),
			withImage(`{"path":"shots/manual.pdf"}`),
			withImage(`{"path":"shots/capture.mov"}`),
			withImage(`{"path":"shots/icon.svg"}`),
			withImage(`{"path":"shots"}`),
			withImage(`{"path":"../secret.png"}`),
			withImage(`{"path":"/etc/secret.png"}`),
			withImage(`{"path":"shots/login.png","caption":"` + strings.Repeat("a", 201) + `"}`),
			withImage(`{"path":"shots/login.png","alt":"Login"}`),
			json.RawMessage(`{"title":"Login","images":` + images(1) + `,"key":"login"}`),
		},
		Body: func(d card.Draft) bool {
			body := d.Body.Image
			return body != nil && len(body.GetImages()) == 2 && len(d.Assets) == 2 &&
				body.GetImages()[0].GetCaption() == "Login" && body.GetImages()[1].GetCaption() == ""
		},
		Site: worksite(),
	})
}

func TestEachImageNamesTheAssetOfTheCardThatHoldsIt(t *testing.T) {
	in := input{Title: "Screens", Images: []picture{{Path: "shots/login.png"}, {Path: "shots/signup.JPG"}}}

	d, err := kind{}.Build(t.Context(), worksite(), in)

	require.NoError(t, err)
	require.Len(t, d.Assets, 2)
	require.Len(t, d.Body.Image.GetImages(), 2)
	for i, asset := range d.Assets {
		assert.Equal(t, asset.GetAssetId(), d.Body.Image.GetImages()[i].GetAssetId())
	}
	assert.Equal(t, "image/png", d.Assets[0].GetMediaType())
	assert.Equal(t, "image/jpeg", d.Assets[1].GetMediaType())
	assert.Equal(t, "photo", d.Symbol)
}

func TestTheFallbackListsThePathsAndTheCaptions(t *testing.T) {
	in := input{Title: "Screens", Images: []picture{
		{Path: "shots/login.png", Caption: "The login screen"},
		{Path: "shots/signup.JPG"},
	}}

	d, err := kind{}.Build(t.Context(), worksite(), in)

	require.NoError(t, err)
	assert.Equal(t, "Screens", d.Title)
	assert.Equal(t, "shots/login.png: The login screen\nshots/signup.JPG", d.Fallback)
}

func TestThePathAndTheCaptionAreStoredTrimmed(t *testing.T) {
	in := input{Title: "  Login  ", Images: []picture{{Path: " shots/login.png\n", Caption: "  Fixed  "}}}

	d, err := kind{}.Build(t.Context(), worksite(), in)

	require.NoError(t, err)
	assert.Equal(t, "Login", d.Title)
	assert.Equal(t, "Fixed", d.Body.Image.GetImages()[0].GetCaption())
	assert.Equal(t, "login.png", d.Assets[0].GetName())
}

func TestABadImageIsNamedByItsPlace(t *testing.T) {
	in := input{Title: "Screens", Images: []picture{{Path: "shots/login.png"}, {Path: "shots/notes.txt"}}}

	_, err := kind{}.Build(t.Context(), worksite(), in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "image 2")
}

func TestNoFileIsCopiedWhenAnImageIsRefused(t *testing.T) {
	site := &countingSite{FakeSite: worksite()}
	in := input{Title: "Screens", Images: []picture{
		{Path: "shots/login.png"},
		{Path: "shots/signup.JPG", Caption: strings.Repeat("a", MaxCaptionLength+1)},
	}}

	_, err := kind{}.Build(t.Context(), site, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Zero(t, site.copies)
}

func TestAFileWhoseContentIsNoImageIsRefused(t *testing.T) {
	site := &mediaSite{FakeSite: worksite(), mediaType: "application/pdf"}
	in := input{Title: "Screens", Images: []picture{{Path: "shots/login.png"}}}

	_, err := kind{}.Build(t.Context(), site, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "application/pdf")
}

func TestTheErrorOfTheSiteReachesTheAgent(t *testing.T) {
	in := input{Title: "Screens", Images: []picture{{Path: "shots/missing.png"}}}

	_, err := kind{}.Build(t.Context(), worksite(), in)

	require.Error(t, err)
	assert.Contains(t, err.Error(), "image 1")
}

func TestTheGalleryHoldsTwelveImages(t *testing.T) {
	pictures := make([]picture, MaxImages)
	for i := range pictures {
		pictures[i] = picture{Path: "shots/login.png", Caption: fmt.Sprintf("Step %d", i+1)}
	}

	d, err := kind{}.Build(t.Context(), worksite(), input{Title: "Steps", Images: pictures})

	require.NoError(t, err)
	assert.Len(t, d.Body.Image.GetImages(), MaxImages)
	assert.Len(t, d.Assets, MaxImages)
}

func TestTheImagesOfACardWeighFiftyMegabytesAtMost(t *testing.T) {
	heavy := make([]byte, 20<<20)
	site := &kindtest.FakeSite{Files: map[string][]byte{"a.png": heavy, "b.png": heavy, "c.png": heavy}}
	in := input{Title: "Screens", Images: []picture{{Path: "a.png"}, {Path: "b.png"}, {Path: "c.png"}}}

	_, err := kind{}.Build(t.Context(), site, in)

	require.ErrorIs(t, err, card.ErrAssetTooLarge)
	assert.Contains(t, err.Error(), "image 3")
	assert.Contains(t, err.Error(), "50 MB")
}

func TestAnImagePastFiftyMegabytesIsNotCopied(t *testing.T) {
	full := make([]byte, 25<<20)
	site := &countingSite{FakeSite: &kindtest.FakeSite{Files: map[string][]byte{
		"a.png": full, "b.png": full, "c.png": []byte("png"),
	}}}
	in := input{Title: "Screens", Images: []picture{{Path: "a.png"}, {Path: "b.png"}, {Path: "c.png"}}}

	_, err := kind{}.Build(t.Context(), site, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "image 3")
	assert.Contains(t, err.Error(), "50 MB")
	assert.Equal(t, 2, site.copies)
}

// countingSite is a FakeSite that counts the files it copies.
type countingSite struct {
	*kindtest.FakeSite
	copies int
}

func (s *countingSite) Asset(ctx context.Context, p string, limit int64) (*hubloov1.CardAsset, error) {
	s.copies++
	return s.FakeSite.Asset(ctx, p, limit)
}

// mediaSite is a FakeSite whose assets all hold mediaType, as a file whose content is not what its
// extension says.
type mediaSite struct {
	*kindtest.FakeSite
	mediaType string
}

func (s *mediaSite) Asset(ctx context.Context, p string, limit int64) (*hubloov1.CardAsset, error) {
	asset, err := s.FakeSite.Asset(ctx, p, limit)
	if err != nil {
		return nil, err
	}
	asset.MediaType = s.mediaType
	return asset, nil
}
