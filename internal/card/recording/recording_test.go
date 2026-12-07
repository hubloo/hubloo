package recording

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// movie stands for the bytes of a video: the fake site reads the media type from the extension.
var movie = []byte("....ftypqt  ")

// site is a worksite holding a QuickTime movie, an MP4 video and a PNG image.
func site() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{
		"rec/signup.mov": movie,
		"rec/signup.mp4": movie,
		"rec/signup.png": []byte("\x89PNG\r\n\x1a\n"),
	}}
}

// chapters returns the JSON of n valid chapters, a second apart.
func chapters(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`{"at":%d,"label":"Step %d"}`, i, i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

// withChapters returns the JSON of a recording of rec/signup.mov holding the chapters given.
func withChapters(list string) json.RawMessage {
	return json.RawMessage(`{"title":"Signup","path":"rec/signup.mov","chapters":` + list + `}`)
}

// seconds returns a pointer to s, as the start of a chapter of the input.
func seconds(s float64) *float64 { return &s }

func TestTheRecordingKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"Signup flow","path":"rec/signup.mov","chapters":[` +
			`{"at":3.2,"label":"Validation"},{"at":9.8,"label":"Code error"}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"path":"rec/signup.mov"}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","path":"rec/signup.mov"}`),
			json.RawMessage(`{"title":"Signup"}`),
			json.RawMessage(`{"title":"Signup","path":"   "}`),
			json.RawMessage(`{"title":"Signup","path":"` + strings.Repeat("a", 1021) + `.mov"}`),
			json.RawMessage(`{"title":"Signup","path":"rec/signup.png"}`),
			json.RawMessage(`{"title":"Signup","path":"rec/signup.gif"}`),
			json.RawMessage(`{"title":"Signup","path":"../signup.mov"}`),
			json.RawMessage(`{"title":"Signup","path":"/tmp/signup.mov"}`),
			withChapters(chapters(13)),
			withChapters(`[{"label":"Validation"}]`),
			withChapters(`[{"at":-1,"label":"Validation"}]`),
			withChapters(`[{"at":86401,"label":"Validation"}]`),
			withChapters(`[{"at":9.8,"label":"Code error"},{"at":3.2,"label":"Validation"}]`),
			withChapters(`[{"at":3.2,"label":"Validation"},{"at":3.2,"label":"Again"}]`),
			withChapters(`[{"at":3.2,"label":"Validation"},{"at":3.2004,"label":"Too close"}]`),
			withChapters(`[{"at":3.2}]`),
			withChapters(`[{"at":3.2,"label":"  "}]`),
			withChapters(`[{"at":3.2,"label":"` + strings.Repeat("a", 81) + `"}]`),
			withChapters(`[{"at":3.2,"label":"Validation","color":"red"}]`),
			json.RawMessage(`{"title":"Signup","path":"rec/signup.mov","autoplay":true}`),
		},
		Body: func(d card.Draft) bool {
			r := d.Body.Recording
			return r != nil && len(d.Assets) == 1 && r.GetAssetId() == d.Assets[0].GetAssetId() &&
				len(r.GetChapters()) == 2
		},
		Site: site(),
	})
}

func TestTheRecordingShowsTheVideoAsTheAssetOfItsCard(t *testing.T) {
	in := input{Title: " Signup flow ", Path: "rec/signup.mp4"}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	assert.Equal(t, "Signup flow", d.Title)
	assert.Equal(t, "film", d.Symbol)
	require.Len(t, d.Assets, 1)
	assert.Equal(t, "video/mp4", d.Assets[0].GetMediaType())
	assert.Equal(t, "signup.mp4", d.Assets[0].GetName())
	assert.Equal(t, d.Assets[0].GetAssetId(), d.Body.Recording.GetAssetId())
	assert.Empty(t, d.Body.Recording.GetChapters())
	assert.Empty(t, d.Key)
}

func TestTheFallbackNamesTheVideoAndListsTheChapters(t *testing.T) {
	in := input{Title: "Signup flow", Path: "rec/signup.mov", Chapters: []chapter{
		{At: seconds(0), Label: "Start"},
		{At: seconds(9.8), Label: "Code error"},
		{At: seconds(3725), Label: "Much later"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	assert.Equal(t, "signup.mov\n0:00 Start\n0:09 Code error\n1:02:05 Much later", d.Fallback)
}

func TestTheChaptersAreStoredToTheMillisecondAndTrimmed(t *testing.T) {
	in := input{Title: "Signup flow", Path: "rec/signup.mov", Chapters: []chapter{
		{At: seconds(3.2), Label: " Validation "},
		{At: seconds(9.8004), Label: "Code error"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	got := d.Body.Recording.GetChapters()
	require.Len(t, got, 2)
	assert.Equal(t, 3200*time.Millisecond, got[0].GetAt().AsDuration())
	assert.Equal(t, "Validation", got[0].GetLabel())
	assert.Equal(t, 9800*time.Millisecond, got[1].GetAt().AsDuration())
}

func TestAChapterIsNamedByItsPlaceWhenRefused(t *testing.T) {
	in := input{Title: "Signup flow", Path: "rec/signup.mov", Chapters: []chapter{
		{At: seconds(3.2), Label: "Validation"},
		{Label: "Code error"},
	}}

	_, err := kind{}.Build(t.Context(), site(), in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "chapter 2")
}

func TestAPathThatNamesNoVideoCopiesNothing(t *testing.T) {
	s := &countingSite{FakeSite: site()}

	_, err := kind{}.Build(t.Context(), s, input{Title: "Signup flow", Path: "rec/signup.png"})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Zero(t, s.assets)
}

func TestAnInvalidInputCopiesNothing(t *testing.T) {
	s := &countingSite{FakeSite: site()}
	in := input{Title: "Signup flow", Path: "rec/signup.mov", Chapters: []chapter{{At: seconds(-1), Label: "x"}}}

	_, err := kind{}.Build(t.Context(), s, in)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Zero(t, s.assets)
}

func TestAMovieWhoseContentIsNoVideoIsRefused(t *testing.T) {
	s := &countingSite{FakeSite: site(), mediaType: "image/png"}

	_, err := kind{}.Build(t.Context(), s, input{Title: "Signup flow", Path: "rec/signup.mov"})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "image/png")
}

func TestTheErrorOfTheSiteIsKept(t *testing.T) {
	_, err := kind{}.Build(t.Context(), site(), input{Title: "Signup flow", Path: "../signup.mov"})

	require.ErrorIs(t, err, card.ErrOutsideSite)
}

// countingSite is a FakeSite that counts the assets it copies and, when mediaType is set, says
// every file holds it, as the real site does from the content of a file.
type countingSite struct {
	*kindtest.FakeSite
	mediaType string
	assets    int
}

func (s *countingSite) Asset(ctx context.Context, p string, limit int64) (*hubloov1.CardAsset, error) {
	s.assets++
	a, err := s.FakeSite.Asset(ctx, p, limit)
	if err != nil || s.mediaType == "" {
		return a, err
	}
	a.MediaType = s.mediaType
	return a, nil
}
