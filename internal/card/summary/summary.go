// Package summary is the card of the tool complete_session: what the session did, in the words of
// the agent and as its worksite counts it. The tool itself lives in agenttools/builtin, where every
// session has it: it builds and shows the card of this package as it completes the session, so
// that a call that gives the summary alone shows the card too.
package summary

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"math"
	"net/url"
	"path"
	"strconv"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module is the Fx module of the card of complete_session. It provides no tool: complete_session
// of agenttools/builtin shows the card, through NewCard.
var Module = fx.Module("card-summary")

const (
	// Title is the title of the card, which an app that cannot draw its body shows.
	Title = "Session complete"
	// MaxSummaryLength is the most characters a summary holds.
	MaxSummaryLength = 4000
	// MaxTestCount is the most tests a count of the tests holds.
	MaxTestCount = 1_000_000_000
	// MaxImages is the most images a summary shows.
	MaxImages = 4
	// MaxPathLength is the most characters the path of an image holds.
	MaxPathLength = 1024
	// MaxCaptionLength is the most characters the caption of an image holds.
	MaxCaptionLength = 200
	// MaxFollowUps is the most follow-ups a summary lists.
	MaxFollowUps = 5
	// MaxFollowUpLength is the most characters a follow-up holds.
	MaxFollowUpLength = 200
)

// imageExtensions are the extensions of the images a summary shows: the pictures the app draws in
// a row, SVG left to the cards that render it.
var imageExtensions = map[string]bool{
	".png": true, ".jpg": true, ".jpeg": true, ".gif": true, ".webp": true, ".heic": true,
}

// pullSegments are the segments of the address of a pull request that come before its number, at
// the forges the agents push to.
var pullSegments = map[string]bool{"pull": true, "pulls": true, "merge_requests": true, "pull-requests": true}

// NewCard returns the tool that builds the summary card of a call of complete_session and shows it
// through cards: complete_session of agenttools/builtin runs it, completing the session through the
// cards it gives as the card is shown.
func NewCard(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives complete_session: the summary of every call, and what a summary
// card adds, each optional.
type input struct {
	Summary     string   `json:"summary"`
	Tests       *tests   `json:"tests"`
	PullRequest string   `json:"pull_request"`
	Images      []image  `json:"images"`
	FollowUps   []string `json:"follow_ups"`
}

// tests are the counts of the tests the agent ran.
type tests struct {
	Passed  int `json:"passed"`
	Failed  int `json:"failed"`
	Skipped int `json:"skipped"`
}

// image is an image of the worksite the card shows.
type image struct {
	Path    string `json:"path"`
	Caption string `json:"caption"`
}

// kind is the Kind of the card of complete_session.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "complete_session",
		Description: "Marks the session as complete and shows the user a summary card of what was done: " +
			"your summary, the changes of the worksite, which the service counts itself, and, when you give " +
			"them, the tests you ran, the pull request, images of the result and what is left for the user " +
			"to do beyond the session.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"summary":{"type":"string","description":"What was done, in one sentence for the user.","minLength":1,"maxLength":4000},` +
			`"tests":{"type":"object","description":"How the tests you ran went, when you ran some.","properties":{` +
			`"passed":{"type":"integer","minimum":0,"maximum":1000000000},` +
			`"failed":{"type":"integer","minimum":0,"maximum":1000000000},` +
			`"skipped":{"type":"integer","minimum":0,"maximum":1000000000}},` +
			`"additionalProperties":false},` +
			`"pull_request":{"type":"string","description":"The address of the pull request of the work, http or https.","maxLength":2000},` +
			`"images":{"type":"array","description":"Images of the worksite that show the result, such as screenshots: PNG, JPEG, GIF, WebP or HEIC.","maxItems":4,` +
			`"items":{"type":"object","properties":{` +
			`"path":{"type":"string","description":"The path of the image, relative to the worksite.","minLength":1,"maxLength":1024},` +
			`"caption":{"type":"string","description":"What the image shows, in a few words.","maxLength":200}},` +
			`"required":["path"],"additionalProperties":false}},` +
			`"follow_ups":{"type":"array","description":"What is left for the user to do beyond the session, such as ` +
			`measuring in production; never work you could still do.","maxItems":5,` +
			`"items":{"type":"string","minLength":1,"maxLength":200}}},` +
			`"required":["summary"],"additionalProperties":false}`),
	}
}

func (kind) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	summary, err := card.Required("summary", in.Summary, MaxSummaryLength)
	if err != nil {
		return card.Draft{}, err
	}
	body := &hubloov1.SummaryCard{Summary: summary}
	if body.Tests, err = buildTests(in.Tests); err != nil {
		return card.Draft{}, err
	}
	if body.PullRequest, err = buildPullRequest(in.PullRequest); err != nil {
		return card.Draft{}, err
	}
	if body.FollowUps, err = buildFollowUps(in.FollowUps); err != nil {
		return card.Draft{}, err
	}
	images, assets, err := buildImages(ctx, site, in.Images)
	if err != nil {
		return card.Draft{}, err
	}
	body.Images = images
	body.Changes = countChanges(ctx, site)
	return card.Draft{
		Title:    Title,
		Fallback: fallback(body),
		Symbol:   "flag.checkered",
		Body:     card.Body{Summary: body},
		Assets:   assets,
	}, nil
}

// buildTests checks the counts of the tests, nil for none given or none above zero: a card shows
// no count of nothing.
func buildTests(t *tests) (*hubloov1.SummaryTests, error) {
	if t == nil {
		return nil, nil
	}
	for _, c := range []struct {
		name string
		n    int
	}{{"passed", t.Passed}, {"failed", t.Failed}, {"skipped", t.Skipped}} {
		if c.n < 0 || c.n > MaxTestCount {
			return nil, card.Invalid("the count of %s tests is %d, not one of 0 to %d", c.name, c.n, MaxTestCount)
		}
	}
	if t.Passed == 0 && t.Failed == 0 && t.Skipped == 0 {
		return nil, nil
	}
	return &hubloov1.SummaryTests{
		Passed:  int32(t.Passed),  //nolint:gosec // bounded by MaxTestCount
		Failed:  int32(t.Failed),  //nolint:gosec // bounded by MaxTestCount
		Skipped: int32(t.Skipped), //nolint:gosec // bounded by MaxTestCount
	}, nil
}

// buildPullRequest makes the link of the pull request at address, named after its number; nil for
// none.
func buildPullRequest(address string) (*hubloov1.CardLink, error) {
	address = strings.TrimSpace(address)
	if address == "" {
		return nil, nil
	}
	link, err := card.Link(pullRequestLabel(address), address)
	if err != nil {
		return nil, fmt.Errorf("pull request: %w", err)
	}
	return link, nil
}

// pullRequestLabel names the pull request at address by its number, as #431, when its address
// holds one; by its address otherwise, cut to the length of the label of a link.
func pullRequestLabel(address string) string {
	if u, err := url.Parse(address); err == nil {
		segments := strings.Split(strings.Trim(u.Path, "/"), "/")
		for i := 1; i < len(segments); i++ {
			if pullSegments[segments[i-1]] && isNumber(segments[i]) {
				return "#" + segments[i]
			}
		}
		if last := segments[len(segments)-1]; isNumber(last) {
			return "#" + last
		}
	}
	label := strings.TrimPrefix(strings.TrimPrefix(address, "https://"), "http://")
	if text.Fits(label, card.MaxLinkLabelLength) {
		return label
	}
	return text.Head(label, card.MaxLinkLabelLength-1) + "…"
}

// isNumber tells whether s is a number of decimal digits.
func isNumber(s string) bool {
	_, err := strconv.ParseUint(s, 10, 64)
	return err == nil
}

// buildFollowUps checks what is left to do, trimmed.
func buildFollowUps(followUps []string) ([]string, error) {
	if len(followUps) > MaxFollowUps {
		return nil, card.Invalid("a summary lists at most %d follow-ups, not %d", MaxFollowUps, len(followUps))
	}
	out := make([]string, 0, len(followUps))
	for i, f := range followUps {
		checked, err := card.Required("follow-up", f, MaxFollowUpLength)
		if err != nil {
			return nil, fmt.Errorf("follow-up %d: %w", i+1, err)
		}
		out = append(out, checked)
	}
	return out, nil
}

// buildImages copies the images of the worksite the card shows into the storage of the service,
// and returns them as the body names them, with the assets of the card.
func buildImages(
	ctx context.Context, site card.Site, images []image,
) ([]*hubloov1.SummaryImage, []*hubloov1.CardAsset, error) {
	if len(images) > MaxImages {
		return nil, nil, card.Invalid("a summary shows at most %d images, not %d", MaxImages, len(images))
	}
	body := make([]*hubloov1.SummaryImage, 0, len(images))
	assets := make([]*hubloov1.CardAsset, 0, len(images))
	for i, img := range images {
		built, asset, err := buildImage(ctx, site, img)
		if err != nil {
			return nil, nil, fmt.Errorf("image %d: %w", i+1, err)
		}
		body = append(body, built)
		assets = append(assets, asset)
	}
	return body, assets, nil
}

// buildImage checks one image and copies its file, refusing one that is no picture before it is
// copied, by its extension, and after, by its content.
func buildImage(ctx context.Context, site card.Site, img image) (*hubloov1.SummaryImage, *hubloov1.CardAsset, error) {
	p, err := card.Required("path", img.Path, MaxPathLength)
	if err != nil {
		return nil, nil, err
	}
	caption := strings.TrimSpace(img.Caption)
	if !text.Fits(caption, MaxCaptionLength) {
		return nil, nil, card.Invalid("the caption has more than %d characters", MaxCaptionLength)
	}
	if !imageExtensions[strings.ToLower(path.Ext(p))] {
		return nil, nil, card.Invalid("%q is not a PNG, JPEG, GIF, WebP or HEIC image", p)
	}
	asset, err := site.Asset(ctx, p, 0)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return nil, nil, card.Invalid("no file %q in the worksite", p)
	case err != nil:
		return nil, nil, fmt.Errorf("copy %q: %w", p, err)
	case !strings.HasPrefix(asset.GetMediaType(), "image/") || asset.GetMediaType() == "image/svg+xml":
		return nil, nil, card.Invalid("%q holds no PNG, JPEG, GIF, WebP or HEIC image", p)
	}
	return &hubloov1.SummaryImage{AssetId: asset.GetAssetId(), Caption: caption}, asset, nil
}

// countChanges counts how the worksite differs from the default branch of its origin, nil when it
// does not differ or cannot tell: a worksite outside a repository completes as well, without a
// count.
func countChanges(ctx context.Context, site card.Site) *hubloov1.SummaryChanges {
	changes, err := site.Diff(ctx)
	if err != nil || len(changes.Files) == 0 {
		return nil
	}
	var added, removed int
	for _, c := range changes.Files {
		added += c.Added
		removed += c.Removed
	}
	return &hubloov1.SummaryChanges{
		Files:     int32(min(len(changes.Files), math.MaxInt32)), //nolint:gosec // bounded just before
		Added:     int32(min(added, math.MaxInt32)),              //nolint:gosec // bounded just before
		Removed:   int32(min(removed, math.MaxInt32)),            //nolint:gosec // bounded just before
		Truncated: changes.Truncated,
	}
}

// fallback is the plain text of the card, line by line: the summary, then the changes, the tests,
// the pull request and what is left to do.
func fallback(body *hubloov1.SummaryCard) string {
	lines := []string{body.GetSummary()}
	if c := body.GetChanges(); c != nil {
		files := strconv.Itoa(int(c.GetFiles()))
		if c.GetTruncated() {
			files += "+"
		}
		lines = append(lines, fmt.Sprintf("%s files changed, +%d -%d", files, c.GetAdded(), c.GetRemoved()))
	}
	if t := body.GetTests(); t != nil {
		var counts []string
		for _, c := range []struct {
			n    int32
			name string
		}{{t.GetPassed(), "passed"}, {t.GetFailed(), "failed"}, {t.GetSkipped(), "skipped"}} {
			if c.n > 0 {
				counts = append(counts, fmt.Sprintf("%d %s", c.n, c.name))
			}
		}
		lines = append(lines, "Tests: "+strings.Join(counts, ", "))
	}
	if pr := body.GetPullRequest(); pr != nil {
		lines = append(lines, "Pull request: "+pr.GetUrl())
	}
	for _, f := range body.GetFollowUps() {
		lines = append(lines, "To do: "+f)
	}
	return strings.Join(lines, "\n")
}
