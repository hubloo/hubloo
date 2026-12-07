package annotation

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

// site is a worksite holding an image of each media type the card meets.
func site() *kindtest.FakeSite {
	return &kindtest.FakeSite{Files: map[string][]byte{
		"shots/dashboard.png": []byte("png"),
		"shots/photo.jpg":     []byte("jpeg"),
		"shots/photo.heic":    []byte("heic"),
		"shots/logo.svg":      []byte("<svg/>"),
		"notes.txt":           []byte("notes"),
	}}
}

func point(x, y int32) *hubloov1.AnnotationPoint {
	return &hubloov1.AnnotationPoint{X: x, Y: y}
}

func mark(shape hubloov1.AnnotationShape, note string, points ...*hubloov1.AnnotationPoint) *hubloov1.AnnotationMark {
	return &hubloov1.AnnotationMark{Shape: shape, Points: points, Note: note}
}

func answer(marks ...*hubloov1.AnnotationMark) *hubloov1.CardAnswer {
	return &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Annotation{
		Annotation: &hubloov1.AnnotationAnswer{Marks: marks},
	}}
}

// annotated is a card of the image shots/dashboard.png, of 400 by 300 pixels.
func annotated() *hubloov1.Card {
	return &hubloov1.Card{
		Title:  "Circle what looks wrong",
		Assets: []*hubloov1.CardAsset{{AssetId: "ast_1", MediaType: "image/png", Width: 400, Height: 300}},
		Body: &hubloov1.Card_Annotation{Annotation: &hubloov1.AnnotationCard{
			AssetId: "ast_1", Path: "shots/dashboard.png",
		}},
	}
}

const (
	box   = hubloov1.AnnotationShape_ANNOTATION_SHAPE_BOX
	arrow = hubloov1.AnnotationShape_ANNOTATION_SHAPE_ARROW
	pen   = hubloov1.AnnotationShape_ANNOTATION_SHAPE_PEN
	words = hubloov1.AnnotationShape_ANNOTATION_SHAPE_TEXT
)

func TestTheAnnotationKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Ask(t, card.Asking[input](kind{}), kindtest.AskCase[input]{
		Case: kindtest.Case[input]{
			Valid: json.RawMessage(`{"path":"shots/dashboard.png","prompt":"Circle what looks wrong"}`),
			Invalid: []json.RawMessage{
				json.RawMessage(`{}`),
				json.RawMessage(`{"path":"shots/dashboard.png"}`),
				json.RawMessage(`{"prompt":"Circle what looks wrong"}`),
				json.RawMessage(`{"path":"shots/dashboard.png","prompt":"` + strings.Repeat("a", 121) + `"}`),
				json.RawMessage(`{"path":"` + strings.Repeat("a", 1001) + `","prompt":"Circle it"}`),
				json.RawMessage(`{"path":"../secret.png","prompt":"Circle it"}`),
				json.RawMessage(`{"path":"notes.txt","prompt":"Circle it"}`),
				json.RawMessage(`{"path":"shots/logo.svg","prompt":"Circle it"}`),
				json.RawMessage(`{"path":"shots/photo.heic","prompt":"Circle it"}`),
				json.RawMessage(`{"path":"shots/dashboard.png","prompt":"Circle it","key":"shot"}`),
				json.RawMessage(`{"path":"shots/dashboard.png","prompt":"Circle it","send_label":"Approve"}`),
			},
			Body: func(d card.Draft) bool {
				a := d.Body.Annotation
				return a != nil && a.GetPath() == "shots/dashboard.png" && len(d.Assets) == 1 &&
					a.GetAssetId() == d.Assets[0].GetAssetId()
			},
			Site: site(),
		},
		Answer: answer(mark(box, "The amount overflows", point(164, 58), point(296, 120))),
		Wrong:  &hubloov1.CardAnswer{Answer: &hubloov1.CardAnswer_Approval{Approval: &hubloov1.ApprovalAnswer{}}},
	})
}

func TestTheCardAsksAboutTheImageItCopied(t *testing.T) {
	d, err := kind{}.Build(t.Context(), site(), input{Path: " shots/photo.jpg ", Prompt: "  Point at the glare\n"})

	require.NoError(t, err)
	assert.Equal(t, "Point at the glare", d.Title)
	assert.Equal(t, "pencil.tip.crop.circle", d.Symbol)
	assert.Equal(t, "Point at the glare\nImage: shots/photo.jpg", d.Fallback)
	require.Len(t, d.Assets, 1)
	assert.Equal(t, "image/jpeg", d.Assets[0].GetMediaType())
	assert.Equal(t, d.Assets[0].GetAssetId(), d.Body.Annotation.GetAssetId())
	assert.Equal(t, "shots/photo.jpg", d.Body.Annotation.GetPath())
}

func TestAnImageWithoutPixelsTheServiceMeasuresIsRefused(t *testing.T) {
	for _, path := range []string{"shots/logo.svg", "shots/photo.heic"} {
		t.Run(path, func(t *testing.T) {
			_, err := kind{}.Build(t.Context(), site(), input{Path: path, Prompt: "Circle it"})

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.Contains(t, err.Error(), "PNG, a JPEG, a GIF or a WebP")
		})
	}
}

func TestAnImageOutsideTheWorksiteIsRefused(t *testing.T) {
	_, err := kind{}.Build(t.Context(), site(), input{Path: "../secret.png", Prompt: "Circle it"})

	require.ErrorIs(t, err, card.ErrOutsideSite)
}

func TestTheAgentReadsEveryMarkWithItsPlaceAndItsNote(t *testing.T) {
	out, err := kind{}.Reply(t.Context(), annotated(), answer(
		mark(box, "The number of subscribers overflows the card", point(296, 120), point(164, 58)),
		mark(arrow, "The button touches the edge", point(250, 160), point(290, 172)),
		mark(pen, "", point(10, 40), point(30, 20), point(60, 50)),
		mark(words, "Too small", point(40, 250)),
	))

	require.NoError(t, err)
	assert.Equal(t, "The user drew 4 marks on the image shots/dashboard.png, numbered in the order drawn, "+
		"with their places in pixels from its top left corner:\n"+
		"1. A box from (164, 58) to (296, 120): The number of subscribers overflows the card\n"+
		"2. An arrow from (250, 160) pointing at (290, 172): The button touches the edge\n"+
		"3. A line drawn by hand from (10, 40) to (60, 50), within the box from (10, 20) to (60, 50)\n"+
		"4. Words written at (40, 250): Too small", out)
}

func TestOneMarkIsCountedInTheSingular(t *testing.T) {
	out, err := kind{}.Reply(t.Context(), annotated(), answer(mark(box, "", point(0, 0), point(400, 300))))

	require.NoError(t, err)
	assert.True(t, strings.HasPrefix(out, "The user drew 1 mark on the image shots/dashboard.png,"), out)
	assert.True(t, strings.HasSuffix(out, "\n1. A box from (0, 0) to (400, 300)"), out)
}

func TestAPhotoTurnedByItsOrientationIsMarkedUpAsItShows(t *testing.T) {
	// The photo stores 400 by 300 pixels, and shows 300 wide and 400 tall.
	photo := &kindtest.FakeSite{Files: map[string][]byte{"shots/photo.jpg": kindtest.JPEG(t, 400, 300, 6)}}
	d, err := kind{}.Build(t.Context(), photo, input{Path: "shots/photo.jpg", Prompt: "Circle the glare"})
	require.NoError(t, err)
	c, err := d.Card()
	require.NoError(t, err)

	out, err := kind{}.Reply(t.Context(), c,
		answer(mark(box, "", point(10, 20), point(290, 390)), mark(words, "Here", point(250, 380))))
	require.NoError(t, err)
	assert.Contains(t, out, "\n1. A box from (10, 20) to (290, 390)\n2. Words written at (250, 380): Here")

	_, err = kind{}.Reply(t.Context(), c, answer(mark(box, "", point(10, 20), point(390, 290))))
	require.ErrorIs(t, err, card.ErrInvalidAnswer, "a mark that fits the stored pixels alone leaves the photo as it shows")
}

func TestTheNoteOfAMarkStaysOnItsLine(t *testing.T) {
	out, err := kind{}.Reply(t.Context(), annotated(),
		answer(mark(arrow, "  Too close\n\nto the edge  ", point(1, 1), point(2, 2))))

	require.NoError(t, err)
	assert.True(t, strings.HasSuffix(out, "\n1. An arrow from (1, 1) pointing at (2, 2): Too close to the edge"), out)
}

func TestACardWithoutPathOrSizeStillReadsItsMarks(t *testing.T) {
	c := &hubloov1.Card{Body: &hubloov1.Card_Annotation{Annotation: &hubloov1.AnnotationCard{AssetId: "ast_1"}}}

	out, err := kind{}.Reply(t.Context(), c, answer(mark(box, "", point(5000, 5000), point(6000, 7000))))

	require.NoError(t, err)
	assert.True(t, strings.HasPrefix(out, "The user drew 1 mark on the image, numbered"), out)
}

func TestAMarkTheCardDoesNotOfferIsRefusedWithoutQuotingIt(t *testing.T) {
	const secret = "the secret words of the user"
	many := make([]*hubloov1.AnnotationMark, 0, MaxMarks+1)
	for range MaxMarks + 1 {
		many = append(many, mark(box, secret, point(0, 0), point(1, 1)))
	}
	scrawl := make([]*hubloov1.AnnotationPoint, 0, MaxPenPoints+1)
	for i := range int32(MaxPenPoints + 1) {
		scrawl = append(scrawl, point(i%400, i%300))
	}
	for name, a := range map[string]*hubloov1.CardAnswer{
		"no marks":              answer(),
		"too many marks":        answer(many...),
		"no shape":              answer(mark(hubloov1.AnnotationShape_ANNOTATION_SHAPE_UNSPECIFIED, secret, point(1, 1))),
		"an unknown shape":      answer(mark(hubloov1.AnnotationShape(99), secret, point(1, 1))),
		"a box of one corner":   answer(mark(box, secret, point(1, 1))),
		"a box of no area":      answer(mark(box, secret, point(1, 1), point(1, 90))),
		"an arrow of 3 points":  answer(mark(arrow, secret, point(1, 1), point(2, 2), point(3, 3))),
		"an arrow of no length": answer(mark(arrow, secret, point(7, 7), point(7, 7))),
		"a line of one point":   answer(mark(pen, secret, point(1, 1))),
		"a line of too many":    answer(mark(pen, secret, scrawl...)),
		"words without words":   answer(mark(words, " \n ", point(1, 1))),
		"words at two points":   answer(mark(words, secret, point(1, 1), point(2, 2))),
		"a point past the side": answer(mark(box, secret, point(1, 1), point(401, 20))),
		"a point past the foot": answer(mark(arrow, secret, point(1, 1), point(20, 401))),
		"a point off both ways": answer(mark(arrow, secret, point(1, 1), point(350, 350))),
		"marks off each way":    answer(mark(box, secret, point(1, 1), point(390, 20)), mark(box, secret, point(1, 1), point(20, 390))),
		"a negative point":      answer(mark(pen, secret, point(-1, 1), point(20, 30))),
		"a note too long":       answer(mark(box, strings.Repeat("a", MaxNoteLength+1), point(1, 1), point(2, 2))),
		"a later bad mark":      answer(mark(box, secret, point(1, 1), point(2, 2)), mark(box, secret, point(1, 1))),
	} {
		t.Run(name, func(t *testing.T) {
			_, err := kind{}.Reply(t.Context(), annotated(), a)

			require.ErrorIs(t, err, card.ErrInvalidAnswer)
			assert.NotContains(t, err.Error(), secret)
			assert.NotContains(t, err.Error(), strings.Repeat("a", 20))
		})
	}
}

func TestABadMarkIsNamedByItsNumber(t *testing.T) {
	_, err := kind{}.Reply(t.Context(), annotated(),
		answer(mark(box, "", point(1, 1), point(2, 2)), mark(arrow, "", point(1, 1))))

	require.ErrorIs(t, err, card.ErrInvalidAnswer)
	assert.Contains(t, err.Error(), "mark 2")
}
