package summary

import (
	"context"
	"encoding/json"
	"errors"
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

// site returns a worksite holding two screenshots and a pitch in PDF, whose changes are changes.
func site(changes ...card.FileChange) *kindtest.FakeSite {
	return &kindtest.FakeSite{
		Files: map[string][]byte{
			"shots/login.png":  []byte("png"),
			"shots/after.jpg":  []byte("jpg"),
			"shots/logo.svg":   []byte("<svg/>"),
			"docs/pitch.pdf":   []byte("pdf"),
			"shots/pitch.png":  []byte("pdf"),
			"shots/large.webp": []byte("webp"),
		},
		Changes: changes,
	}
}

// withSummary returns the JSON of a call that gives the summary and the fields given.
func withSummary(fields string) json.RawMessage {
	return json.RawMessage(`{"summary":"Fixed the login",` + fields + `}`)
}

func TestTheSummaryKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"summary":"Fixed the login redirect.","tests":{"passed":1284,"failed":0},` +
			`"pull_request":"https://github.com/acme/app/pull/431",` +
			`"images":[{"path":"shots/login.png","caption":"The login page"},{"path":"shots/after.jpg"}],` +
			`"follow_ups":["Watch the error rate for a week"]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{}`),
			json.RawMessage(`{"summary":"  "}`),
			json.RawMessage(`{"summary":"` + strings.Repeat("a", MaxSummaryLength+1) + `"}`),
			withSummary(`"color":"red"`),
			withSummary(`"tests":{"passed":-1}`),
			withSummary(`"tests":{"failed":1000000001}`),
			withSummary(`"tests":{"passed":1,"flaky":2}`),
			withSummary(`"pull_request":"javascript:alert(1)"`),
			withSummary(`"pull_request":"https://user:secret@github.com/acme/app/pull/1"`),
			withSummary(`"pull_request":"github.com/acme/app/pull/1"`),
			withSummary(`"images":[{"path":"missing.png"}]`),
			withSummary(`"images":[{"path":"../outside.png"}]`),
			withSummary(`"images":[{"path":"/etc/shot.png"}]`),
			withSummary(`"images":[{"path":"shots/logo.svg"}]`),
			withSummary(`"images":[{"path":"docs/pitch.pdf"}]`),
			withSummary(`"images":[{"path":" "}]`),
			withSummary(`"images":[{"path":"shots/login.png","caption":"` + strings.Repeat("a", MaxCaptionLength+1) + `"}]`),
			withSummary(`"images":` + images(MaxImages+1)),
			withSummary(`"follow_ups":[""]`),
			withSummary(`"follow_ups":["` + strings.Repeat("a", MaxFollowUpLength+1) + `"]`),
			withSummary(`"follow_ups":` + followUps(MaxFollowUps+1)),
		},
		Body: func(d card.Draft) bool {
			s := d.Body.Summary
			return s != nil && s.GetSummary() == "Fixed the login redirect." && len(s.GetImages()) == 2 &&
				len(d.Assets) == 2 && s.GetPullRequest() != nil && s.GetTests() != nil && len(s.GetFollowUps()) == 1
		},
		Site: site(),
	})
}

// images returns the JSON of n images of the worksite.
func images(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = `{"path":"shots/login.png"}`
	}
	return "[" + strings.Join(items, ",") + "]"
}

// followUps returns the JSON of n follow-ups.
func followUps(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`"Step %d"`, i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

func TestASummaryAloneMakesTheCardOfTheSummary(t *testing.T) {
	d, err := kind{}.Build(t.Context(), site(), input{Summary: "  Fixed the login.  "})

	require.NoError(t, err)
	assert.Equal(t, Title, d.Title)
	assert.Equal(t, "flag.checkered", d.Symbol)
	assert.Empty(t, d.Key, "a later summary would replace this one in place")
	assert.Equal(t, "Fixed the login.", d.Fallback)
	body := d.Body.Summary
	assert.Equal(t, "Fixed the login.", body.GetSummary())
	assert.Nil(t, body.GetChanges())
	assert.Nil(t, body.GetTests())
	assert.Nil(t, body.GetPullRequest())
	assert.Empty(t, body.GetImages())
	assert.Empty(t, body.GetFollowUps())
	assert.Empty(t, d.Assets)
}

func TestTheChangesAreCountedFromTheWorksite(t *testing.T) {
	changes := []card.FileChange{
		{Path: "login.go", Status: "modified", Added: 120, Removed: 30},
		{Path: "login_test.go", Status: "added", Added: 66},
		{Path: "logo.png", Status: "modified"},
		{Path: "old.go", Status: "deleted", Removed: 11},
	}

	d, err := kind{}.Build(t.Context(), site(changes...), input{Summary: "Done."})

	require.NoError(t, err)
	got := d.Body.Summary.GetChanges()
	require.NotNil(t, got)
	assert.Equal(t, int32(4), got.GetFiles())
	assert.Equal(t, int32(186), got.GetAdded())
	assert.Equal(t, int32(41), got.GetRemoved())
	assert.False(t, got.GetTruncated())
	assert.Equal(t, "Done.\n4 files changed, +186 -41", d.Fallback)
}

func TestTheChangesOfATruncatedDiffAreTheLeastTheyAre(t *testing.T) {
	changes := make([]card.FileChange, 500)
	for i := range changes {
		changes[i] = card.FileChange{Path: fmt.Sprintf("f%d.go", i), Status: "added", Added: 1}
	}
	truncated := site(changes...)
	truncated.Truncated = true

	d, err := kind{}.Build(t.Context(), truncated, input{Summary: "Done."})

	require.NoError(t, err)
	assert.True(t, d.Body.Summary.GetChanges().GetTruncated())
	assert.Equal(t, "Done.\n500+ files changed, +500 -0", d.Fallback)
}

// failingDiff is a worksite whose changes cannot be read, as a folder outside a repository.
type failingDiff struct {
	*kindtest.FakeSite
}

func (failingDiff) Diff(context.Context, ...string) (card.Changes, error) {
	return card.Changes{}, errors.New("not a git repository")
}

func TestAWorksiteWhoseChangesCannotBeReadCompletesWithoutACount(t *testing.T) {
	d, err := kind{}.Build(t.Context(), failingDiff{site()}, input{Summary: "Done."})

	require.NoError(t, err)
	assert.Nil(t, d.Body.Summary.GetChanges())
	assert.Equal(t, "Done.", d.Fallback)
}

func TestTestsCountedZeroShowNothing(t *testing.T) {
	d, err := kind{}.Build(t.Context(), site(), input{Summary: "Done.", Tests: &tests{}})

	require.NoError(t, err)
	assert.Nil(t, d.Body.Summary.GetTests())
}

func TestTheFallbackTellsEveryPartButTheImages(t *testing.T) {
	in := input{
		Summary:     "Fixed the login.",
		Tests:       &tests{Passed: 1280, Failed: 4, Skipped: 2},
		PullRequest: "https://github.com/acme/app/pull/431",
		Images:      []image{{Path: "shots/login.png"}},
		FollowUps:   []string{" Watch the error rate ", "Tell support"},
	}

	d, err := kind{}.Build(t.Context(), site(card.FileChange{Path: "a.go", Added: 3, Removed: 1}), in)

	require.NoError(t, err)
	assert.Equal(t, "Fixed the login.\n1 files changed, +3 -1\nTests: 1280 passed, 4 failed, 2 skipped\n"+
		"Pull request: https://github.com/acme/app/pull/431\nTo do: Watch the error rate\nTo do: Tell support", d.Fallback)
	assert.Equal(t, []string{"Watch the error rate", "Tell support"}, d.Body.Summary.GetFollowUps())
}

func TestTheFallbackLeavesOutTheTestsCountedZero(t *testing.T) {
	d, err := kind{}.Build(t.Context(), site(), input{Summary: "Done.", Tests: &tests{Failed: 2}})

	require.NoError(t, err)
	assert.Equal(t, "Done.\nTests: 2 failed", d.Fallback)
}

func TestTheImagesAreCopiedAsAssetsTheBodyNames(t *testing.T) {
	in := input{Summary: "Done.", Images: []image{
		{Path: "shots/login.png", Caption: "  The login page  "},
		{Path: "shots/large.webp"},
	}}

	d, err := kind{}.Build(t.Context(), site(), in)

	require.NoError(t, err)
	shown := d.Body.Summary.GetImages()
	require.Len(t, shown, 2)
	require.Len(t, d.Assets, 2)
	for i, img := range shown {
		assert.Equal(t, d.Assets[i].GetAssetId(), img.GetAssetId())
	}
	assert.Equal(t, "The login page", shown[0].GetCaption())
	assert.Empty(t, shown[1].GetCaption())
	assert.Equal(t, "image/webp", d.Assets[1].GetMediaType())
}

// pdfSite is a worksite whose every file holds a PDF, whatever its extension says.
type pdfSite struct {
	*kindtest.FakeSite
}

func (s pdfSite) Asset(ctx context.Context, p string, limit int64) (*hubloov1.CardAsset, error) {
	asset, err := s.FakeSite.Asset(ctx, p, limit)
	if err != nil {
		return nil, err
	}
	asset.MediaType = "application/pdf"
	return asset, nil
}

func TestAnImageWhoseContentIsNoPictureIsRefused(t *testing.T) {
	_, err := kind{}.Build(t.Context(), pdfSite{site()}, input{Summary: "Done.", Images: []image{{Path: "shots/pitch.png"}}})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.ErrorContains(t, err, "image 1")
}

func TestTheErrorsOfTheWorksiteTheAgentCannotFixAreNotItsInput(t *testing.T) {
	_, err := kind{}.Build(t.Context(), brokenAssets{site()}, input{Summary: "Done.", Images: []image{{Path: "shots/login.png"}}})

	require.Error(t, err)
	assert.NotErrorIs(t, err, agenttools.ErrInvalidInput)
}

// brokenAssets is a worksite whose storage fails.
type brokenAssets struct {
	*kindtest.FakeSite
}

func (brokenAssets) Asset(context.Context, string, int64) (*hubloov1.CardAsset, error) {
	return nil, errors.New("disk full")
}

func TestThePullRequestIsNamedAfterItsNumber(t *testing.T) {
	for address, label := range map[string]string{
		"https://github.com/acme/app/pull/431":                     "#431",
		"https://github.com/acme/app/pull/431/files":               "#431",
		"https://gitlab.com/acme/app/-/merge_requests/12":          "#12",
		"https://bitbucket.org/acme/app/pull-requests/7/overview":  "#7",
		"https://forge.example.com/reviews/88":                     "#88",
		"https://forge.example.com/acme/app/review?id=3":           "forge.example.com/acme/app/review?id=3",
		"https://example.com/" + strings.Repeat("a", 100):          "example.com/" + strings.Repeat("a", 67) + "…",
		"http://localhost:3000/acme/app/pulls/5#discussion_r12345": "#5",
	} {
		t.Run(address, func(t *testing.T) {
			d, err := kind{}.Build(t.Context(), site(), input{Summary: "Done.", PullRequest: "  " + address + " "})

			require.NoError(t, err)
			assert.Equal(t, label, d.Body.Summary.GetPullRequest().GetLabel())
			assert.Equal(t, address, d.Body.Summary.GetPullRequest().GetUrl())
		})
	}
}
