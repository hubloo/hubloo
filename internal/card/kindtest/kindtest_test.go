package kindtest_test

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	imagepng "image/png"
	"runtime"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

type input struct {
	Name string `json:"name"`
}

// toy shows a timeline titled with the name of its input; its fields break one rule each.
type toy struct {
	name     string
	describe string
	schema   string
	noTitle  bool
	noText   bool
	noBody   bool
	lenient  bool
	forged   bool
}

func (k toy) Tool() card.Tool {
	t := card.Tool{
		Name:        "show_toy",
		Description: "Shows a toy card.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{"name":{"type":"string"}}}`),
	}
	if k.name != "" {
		t.Name = k.name
	}
	if k.describe != "" {
		t.Description = k.describe
	}
	if k.schema != "" {
		t.InputSchema = json.RawMessage(k.schema)
	}
	return t
}

func (k toy) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	if in.Name == "" && !k.lenient {
		return card.Draft{}, fmt.Errorf("%w: name is empty", agenttools.ErrInvalidInput)
	}
	d := card.Draft{Title: in.Name, Fallback: "A toy.", Body: card.Body{Timeline: &hubloov1.TimelineCard{}}}
	if k.noTitle {
		d.Title = ""
	}
	if k.noText {
		d.Fallback = ""
	}
	if k.noBody {
		d.Body = card.Body{}
	}
	if k.forged {
		d.Assets = []*hubloov1.CardAsset{{AssetId: "ast_forged", MediaType: "image/png"}}
	}
	return d, nil
}

// copier shows the image shot.png of the worksite, which it copies before it checks the name.
type copier struct{ toy }

func (k copier) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	a, err := site.Asset(ctx, "shot.png", 0)
	if err != nil {
		return card.Draft{}, err
	}
	d, err := k.toy.Build(ctx, site, in)
	if err != nil {
		return card.Draft{}, err
	}
	d.Assets = []*hubloov1.CardAsset{a}
	return d, nil
}

// hoarder copies shot.png through a site of its own rather than the one it is given, so that no
// tool knows of the copy.
type hoarder struct {
	toy
	site *kindtest.FakeSite
}

func (k hoarder) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	if _, err := k.site.Asset(ctx, "shot.png", 0); err != nil {
		return card.Draft{}, err
	}
	return k.toy.Build(ctx, site, in)
}

// shotSite is a worksite that holds the image shot.png.
func shotSite() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{"shot.png": []byte("png")}}
}

// question asks the user to approve the action its input names.
type question struct {
	toy
	keyed bool
	empty bool
}

var _ card.Asking[input] = question{}

func (q question) Build(ctx context.Context, site card.Site, in input) (card.Draft, error) {
	d, err := q.toy.Build(ctx, site, in)
	if err != nil {
		return d, err
	}
	d.Body = card.Body{Approval: &hubloov1.ApprovalCard{Action: in.Name}}
	if q.keyed {
		d.Key = "k"
	}
	return d, nil
}

func (q question) Reply(_ context.Context, _ *hubloov1.Card, a *hubloov1.CardAnswer) (string, error) {
	if q.empty {
		return "", nil
	}
	if a.GetApproval() == nil {
		return "", errors.New("the answer is not an approval")
	}
	return "The user approved.", nil
}

// lax is an asking kind that accepts every answer.
type lax struct{ question }

func (lax) Reply(context.Context, *hubloov1.Card, *hubloov1.CardAnswer) (string, error) {
	return "ok", nil
}

// recorder stands in for the *testing.T of a failing kind: it keeps what the helper reports, and
// stops the goroutine on a fatal one, as testing does.
type recorder struct {
	testing.TB
	failures []string
}

func (r *recorder) Helper() {}

func (r *recorder) Errorf(format string, args ...any) {
	r.failures = append(r.failures, fmt.Sprintf(format, args...))
}

func (r *recorder) Fatalf(format string, args ...any) {
	r.Errorf(format, args...)
	runtime.Goexit()
}

func (r *recorder) Context() context.Context { return context.Background() }

// failures runs run against a recorder and returns what it reported.
func failures(run func(tb testing.TB)) string {
	r := &recorder{}
	done := make(chan struct{})
	go func() {
		defer close(done)
		run(r)
	}()
	<-done
	return strings.ToLower(strings.Join(r.failures, "\n"))
}

var (
	validCase = kindtest.Case[input]{
		Valid:   json.RawMessage(`{"name":"plan"}`),
		Invalid: []json.RawMessage{json.RawMessage(`{"name":""}`), json.RawMessage(`{"nope":1}`)},
		Body:    func(d card.Draft) bool { return d.Body.Timeline != nil },
	}
	askCase = kindtest.AskCase[input]{
		Case: kindtest.Case[input]{
			Valid:   json.RawMessage(`{"name":"plan"}`),
			Invalid: []json.RawMessage{json.RawMessage(`{"name":""}`)},
			Body:    func(d card.Draft) bool { return d.Body.Approval != nil },
		},
		Answer: &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Approval{Approval: &hubloov1.ApprovalAnswer{}}},
		Wrong:  &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Text{Text: "no"}},
	}
)

func TestShowPassesAKindThatKeepsTheContract(t *testing.T) {
	kindtest.Show(t, toy{}, validCase)
}

func TestAskPassesAnAskingKindThatKeepsTheContract(t *testing.T) {
	kindtest.Ask(t, question{}, askCase)
}

func TestShowPassesAKindThatCopiesBeforeItRefuses(t *testing.T) {
	c := validCase
	c.Site = shotSite()

	kindtest.Show(t, copier{}, c)

	assert.Len(t, c.Site.Assets(), 1, "the card of the Valid input keeps its image, the Invalid inputs leave none")
}

func TestShowReportsTheBrokenRules(t *testing.T) {
	hoarded := validCase
	hoarded.Site = shotSite()
	noBodyCheck := validCase
	noBodyCheck.Body = nil
	bodyRefused := validCase
	bodyRefused.Body = func(card.Draft) bool { return false }
	validRefused := validCase
	validRefused.Valid = json.RawMessage(`{"name":""}`)
	noValid := validCase
	noValid.Valid = nil
	tests := map[string]struct {
		kind card.Kind[input]
		c    kindtest.Case[input]
		want string
	}{
		"EmptyTitle":          {toy{noTitle: true}, validCase, "title"},
		"EmptyFallback":       {toy{noText: true}, validCase, "fallback"},
		"NoBody":              {toy{noBody: true}, validCase, "body"},
		"BadName":             {toy{name: "Show-Toy"}, validCase, "name"},
		"LongName":            {toy{name: strings.Repeat("a", 65)}, validCase, "name"},
		"NoCardInDescription": {toy{describe: "Shows a thing."}, validCase, "description"},
		"SchemaNotObject":     {toy{schema: `{"type":"string"}`}, validCase, "schema"},
		"InvalidAccepted":     {toy{lenient: true}, validCase, "invalid"},
		"BodyCheckFails":      {toy{}, bodyRefused, "body"},
		"ValidRefused":        {toy{}, validRefused, "valid"},
		"NoValid":             {toy{}, noValid, "valid"},
		"NoBodyCheck":         {toy{}, noBodyCheck, "body"},
		"ForgedAsset":         {toy{forged: true}, validCase, "not one the site holds"},
		"AssetLeftBehind":     {hoarder{site: hoarded.Site}, hoarded, "input 0 leaves 1 assets"},
	}
	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			got := failures(func(tb testing.TB) { kindtest.CheckShow(tb, tt.kind, tt.c) })

			require.NotEmpty(t, got)
			assert.Contains(t, got, tt.want)
		})
	}
}

func TestShowAcceptsAnAskingKindAsAPlainKind(t *testing.T) {
	got := failures(func(tb testing.TB) { kindtest.CheckShow(tb, question{}, askCase.Case) })

	assert.Empty(t, got)
}

func TestAskReportsTheBrokenRules(t *testing.T) {
	noAnswer := askCase
	noAnswer.Answer = nil
	noWrong := askCase
	noWrong.Wrong = nil
	refused := askCase
	refused.Answer = askCase.Wrong
	tests := map[string]struct {
		kind card.Asking[input]
		c    kindtest.AskCase[input]
		want string
	}{
		"EmptyReply":     {question{empty: true}, askCase, "reply"},
		"WrongAccepted":  {lax{}, askCase, "wrong"},
		"AnswerRefused":  {question{}, refused, "answer"},
		"KeyedCard":      {question{keyed: true}, askCase, "key"},
		"NoAnswerGiven":  {question{}, noAnswer, "answer"},
		"NoWrongGiven":   {question{}, noWrong, "wrong"},
		"BrokenContract": {question{toy: toy{noTitle: true}}, askCase, "title"},
	}
	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			got := failures(func(tb testing.TB) { kindtest.CheckAsk(tb, tt.kind, tt.c) })

			require.NotEmpty(t, got)
			assert.Contains(t, got, tt.want)
		})
	}
}

func TestFakeSite(t *testing.T) {
	site := &kindtest.FakeSite{
		Files: map[string][]byte{
			"a/shot.png": []byte("png"),
			"big.png":    make([]byte, 20),
			"note.txt":   []byte("text"),
			"clip.MOV":   []byte("mov"),
		},
		Changes: []card.FileChange{
			{Path: "a.go", Status: "modified"}, {Path: "b.go", Status: "added"}, {Path: "cmd/main.go", Status: "modified"},
		},
	}
	ctx := t.Context()

	t.Run("ReadReturnsTheFile", func(t *testing.T) {
		got, err := site.Read(ctx, "note.txt", 0)

		require.NoError(t, err)
		assert.Equal(t, "text", string(got))
	})

	t.Run("ReadLimitLowersTheCap", func(t *testing.T) {
		_, err := site.Read(ctx, "big.png", 10)

		require.ErrorIs(t, err, card.ErrAssetTooLarge)
	})

	t.Run("ReadCapsAtTheBase", func(t *testing.T) {
		huge := &kindtest.FakeSite{Files: map[string][]byte{"h": make([]byte, card.MaxReadBytes+1)}}

		_, err := huge.Read(ctx, "h", 0)
		require.ErrorIs(t, err, card.ErrAssetTooLarge)
		_, err = huge.Read(ctx, "h", card.MaxReadBytes*2)
		require.ErrorIs(t, err, card.ErrAssetTooLarge, "a limit never raises the cap")
	})

	t.Run("AssetCapsAtTheBase", func(t *testing.T) {
		huge := &kindtest.FakeSite{Files: map[string][]byte{"h.png": make([]byte, card.MaxAssetBytes+1)}}

		_, err := huge.Asset(ctx, "h.png", 0)

		require.ErrorIs(t, err, card.ErrAssetTooLarge)
	})

	t.Run("OutsideTheSite", func(t *testing.T) {
		for _, p := range []string{"../x.png", "a/../../x.png", "/etc/passwd"} {
			_, err := site.Read(ctx, p, 0)
			require.ErrorIs(t, err, card.ErrOutsideSite, p)
			_, err = site.Asset(ctx, p, 0)
			require.ErrorIs(t, err, card.ErrOutsideSite, p)
		}
	})

	t.Run("UnknownPathIsAnInputError", func(t *testing.T) {
		_, err := site.Read(ctx, "nope.txt", 0)
		require.ErrorIs(t, err, agenttools.ErrInvalidInput)
		_, err = site.Asset(ctx, "nope.png", 0)
		require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	})

	t.Run("AssetOfAnImageHasItsSize", func(t *testing.T) {
		var png bytes.Buffer
		require.NoError(t, imagepng.Encode(&png, image.NewGray(image.Rect(0, 0, 3, 2))))
		shots := &kindtest.FakeSite{Files: map[string][]byte{"shot.png": png.Bytes()}}

		a, err := shots.Asset(ctx, "shot.png", 0)

		require.NoError(t, err)
		assert.Equal(t, [2]int32{3, 2}, [2]int32{a.GetWidth(), a.GetHeight()})
		other, err := site.Asset(ctx, "a/shot.png", 0)
		require.NoError(t, err)
		assert.Zero(t, other.GetWidth(), "bytes that decode as no image have no size")
	})

	t.Run("AssetTakesTheMediaTypeOfTheExtension", func(t *testing.T) {
		a, err := site.Asset(ctx, "a/shot.png", 0)
		require.NoError(t, err)
		assert.Equal(t, "image/png", a.GetMediaType())
		assert.Equal(t, int64(3), a.GetSizeBytes())
		assert.Equal(t, "shot.png", a.GetName())
		assert.True(t, id.HasPrefix(a.GetAssetId(), "ast"))

		mov, err := site.Asset(ctx, "clip.MOV", 0)
		require.NoError(t, err)
		assert.Equal(t, "video/quicktime", mov.GetMediaType())
	})

	t.Run("AssetsAreHeldInTheOrderCopied", func(t *testing.T) {
		held := shotSite()
		held.Files["note.txt"] = []byte("text")

		first, err := held.Asset(ctx, "shot.png", 0)
		require.NoError(t, err)
		_, err = held.Asset(ctx, "note.txt", 0)
		require.ErrorIs(t, err, card.ErrUnsupportedMedia)
		second, err := held.Asset(ctx, "shot.png", 0)
		require.NoError(t, err)

		assert.Equal(t, []string{first.GetAssetId(), second.GetAssetId()}, held.Assets(), "a new asset at every copy")
	})

	t.Run("AssetLimitLowersTheCap", func(t *testing.T) {
		_, err := site.Asset(ctx, "big.png", 10)

		require.ErrorIs(t, err, card.ErrAssetTooLarge)
	})

	t.Run("AssetRefusesAMediaTypeTheAppDoesNotDraw", func(t *testing.T) {
		_, err := site.Asset(ctx, "note.txt", 0)

		require.ErrorIs(t, err, card.ErrUnsupportedMedia)
	})

	t.Run("DiffFiltersByPaths", func(t *testing.T) {
		all, err := site.Diff(ctx)
		require.NoError(t, err)
		assert.Len(t, all.Files, 3)
		assert.False(t, all.Truncated)

		some, err := site.Diff(ctx, "b.go")
		require.NoError(t, err)
		assert.Equal(t, card.Changes{Files: []card.FileChange{{Path: "b.go", Status: "added"}}}, some)

		under, err := site.Diff(ctx, "./cmd/")
		require.NoError(t, err)
		assert.Equal(t, card.Changes{Files: []card.FileChange{{Path: "cmd/main.go", Status: "modified"}}}, under,
			"a folder gives the changes under it")

		_, err = site.Diff(ctx, "../b.go")
		require.ErrorIs(t, err, card.ErrOutsideSite)
	})

	t.Run("DiffSaysWhenItIsTruncated", func(t *testing.T) {
		truncated := &kindtest.FakeSite{Changes: site.Changes, Truncated: true}

		got, err := truncated.Diff(ctx, "b.go")

		require.NoError(t, err)
		assert.True(t, got.Truncated)
	})

	t.Run("EmptySiteHoldsNothing", func(t *testing.T) {
		_, err := (&kindtest.FakeSite{}).Read(ctx, "a", 0)

		require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	})
}
