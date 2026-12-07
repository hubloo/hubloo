package open

import (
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

// withTarget returns the JSON of a card holding the one target given.
func withTarget(target string) json.RawMessage {
	return json.RawMessage(`{"title":"The build","targets":[` + target + `]}`)
}

// build builds the card of the targets given, under a fixed title.
func build(t *testing.T, targets ...target) (card.Draft, error) {
	t.Helper()
	return kind{}.Build(t.Context(), &kindtest.FakeSite{}, input{Title: "The build", Targets: targets})
}

func TestTheOpenCardKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"The widget target","targets":[` +
			`{"kind":"file","path":"apps/mac/project.yml"},` +
			`{"kind":"finder","path":"out/"},` +
			`{"kind":"terminal"},` +
			`{"kind":"url","url":"http://localhost:5173","label":"Dev server"}]}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"targets":[{"kind":"terminal"}]}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","targets":[{"kind":"terminal"}]}`),
			json.RawMessage(`{"title":"The build","targets":[]}`),
			json.RawMessage(`{"title":"The build","targets":[` +
				strings.Repeat(`{"kind":"terminal"},`, 6) + `{"kind":"terminal"}]}`),
			withTarget(`{"path":"README.md"}`),
			withTarget(`{"kind":"editor","path":"README.md"}`),
			withTarget(`{"kind":"file"}`),
			withTarget(`{"kind":"file","path":"./"}`),
			withTarget(`{"kind":"file","path":"/etc/hosts"}`),
			withTarget(`{"kind":"finder","path":"~/Desktop"}`),
			withTarget(`{"kind":"finder","path":"../other"}`),
			withTarget(`{"kind":"terminal","path":"out/../../other"}`),
			withTarget(`{"kind":"file","path":"README.md\nnotes.md"}`),
			withTarget(`{"kind":"file","path":"` + strings.Repeat("a", 1025) + `"}`),
			withTarget(`{"kind":"file","path":"README.md","url":"https://example.com"}`),
			withTarget(`{"kind":"url"}`),
			withTarget(`{"kind":"url","url":"javascript:alert(1)"}`),
			withTarget(`{"kind":"url","url":"file:///etc/hosts"}`),
			withTarget(`{"kind":"url","url":"https://user:secret@example.com"}`),
			withTarget(`{"kind":"url","url":"https://example.com","path":"README.md"}`),
			withTarget(`{"kind":"terminal","label":"` + strings.Repeat("a", 81) + `"}`),
			withTarget(`{"kind":"terminal","app":"iTerm"}`),
			json.RawMessage(`{"title":"The build","targets":[{"kind":"terminal"}],"color":"red"}`),
		},
		Body: func(d card.Draft) bool { return d.Body.Open != nil && len(d.Body.Open.GetTargets()) == 4 },
	})
}

func TestTheFallbackSaysWhatEachTargetOpens(t *testing.T) {
	d, err := build(t,
		target{Kind: "file", Path: "apps/mac/project.yml"},
		target{Kind: "finder", Path: "out"},
		target{Kind: "terminal"},
		target{Kind: "url", URL: "http://localhost:5173", Label: "Dev server"},
	)

	require.NoError(t, err)
	assert.Equal(t, "The build", d.Title)
	assert.Equal(t, "arrow.up.forward.app", d.Symbol)
	assert.Equal(t, "Open apps/mac/project.yml\n"+
		"Show out in the Finder\n"+
		"Open a terminal in the worksite\n"+
		"Dev server: Open http://localhost:5173", d.Fallback)
}

func TestTheKindOfATargetIsStoredAsNamed(t *testing.T) {
	for name, want := range map[string]hubloov1.OpenTargetKind{
		"file":     hubloov1.OpenTargetKind_OPEN_TARGET_KIND_FILE,
		"finder":   hubloov1.OpenTargetKind_OPEN_TARGET_KIND_FINDER,
		"terminal": hubloov1.OpenTargetKind_OPEN_TARGET_KIND_TERMINAL,
	} {
		t.Run(name, func(t *testing.T) {
			d, err := build(t, target{Kind: name, Path: "out"})

			require.NoError(t, err)
			assert.Equal(t, want, d.Body.Open.GetTargets()[0].GetKind())
		})
	}
}

func TestAPathIsStoredCleanedAndRelativeToTheWorksite(t *testing.T) {
	for given, want := range map[string]string{
		"out/":            "out",
		"./out":           "out",
		"  out/build  ":   "out/build",
		"out/../dist":     "dist",
		"a//b/./c":        "a/b/c",
		"src/~backup.txt": "src/~backup.txt",
	} {
		t.Run(given, func(t *testing.T) {
			d, err := build(t, target{Kind: "file", Path: given})

			require.NoError(t, err)
			assert.Equal(t, want, d.Body.Open.GetTargets()[0].GetPath())
		})
	}
}

func TestAFolderTargetWithoutPathIsTheWorksite(t *testing.T) {
	for _, given := range []string{"", ".", "./", " "} {
		t.Run(given, func(t *testing.T) {
			d, err := build(t, target{Kind: "finder", Path: given}, target{Kind: "terminal", Path: given})

			require.NoError(t, err)
			for _, built := range d.Body.Open.GetTargets() {
				assert.Empty(t, built.GetPath())
			}
		})
	}
}

func TestAPathThatLeavesTheWorksiteIsRefused(t *testing.T) {
	for _, given := range []string{"..", "../x", "a/../../x", "/Users/someone", "~", "~/Desktop", "~root/x"} {
		t.Run(given, func(t *testing.T) {
			_, err := build(t, target{Kind: "finder", Path: given})

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
		})
	}
}

func TestAPageIsStoredWithItsLabelTrimmed(t *testing.T) {
	d, err := build(t,
		target{Kind: "url", URL: " https://github.com/hubloo/hubloo/pull/42 ", Label: "  The pull request "},
		target{Kind: "url", URL: "http://localhost:5173"},
	)

	require.NoError(t, err)
	targets := d.Body.Open.GetTargets()
	assert.Equal(t, "https://github.com/hubloo/hubloo/pull/42", targets[0].GetUrl())
	assert.Equal(t, "The pull request", targets[0].GetLabel())
	assert.Empty(t, targets[0].GetPath())
	assert.Equal(t, "http://localhost:5173", targets[1].GetUrl())
	assert.Empty(t, targets[1].GetLabel())
}

func TestABadTargetIsNamedByItsPlace(t *testing.T) {
	_, err := build(t, target{Kind: "terminal"}, target{Kind: "file", Path: "../secrets"})

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "target 2")
}

func TestTheToolIsNamedOpen(t *testing.T) {
	tool := New(nil)

	assert.Equal(t, "open", tool.Name())
	_, waits := tool.(agenttools.Waiting)
	assert.False(t, waits, "the card shows and returns at once")
}
