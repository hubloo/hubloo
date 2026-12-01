package attachment_test

import (
	"bytes"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"image/png"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/attachment"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// webp is a lossless WebP of 6 by 4 pixels.
var webp = []byte{
	0x52, 0x49, 0x46, 0x46, 0x2c, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
	0x56, 0x50, 0x38, 0x4c, 0x20, 0x00, 0x00, 0x00, 0x2f, 0x05, 0xc0, 0x00,
	0x00, 0xb9, 0x8c, 0xe8, 0x7f, 0xec, 0x22, 0xa2, 0xff, 0x01, 0x85, 0x6c,
	0x23, 0x40, 0x07, 0x76, 0xfe, 0x62, 0x3f, 0xc2, 0xa0, 0x0c, 0x60, 0x4c,
	0x00, 0x44, 0x4a, 0x0e,
}

// animatedWebP is an animated WebP of 4 by 4 pixels, two frames, lossless: its header reads, its
// frames do not.
var animatedWebP = []byte{
	0x52, 0x49, 0x46, 0x46, 0x84, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
	0x56, 0x50, 0x38, 0x58, 0x0a, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
	0x03, 0x00, 0x00, 0x03, 0x00, 0x00, 0x41, 0x4e, 0x49, 0x4d, 0x06, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x41, 0x4e, 0x4d, 0x46,
	0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00,
	0x00, 0x03, 0x00, 0x00, 0x64, 0x00, 0x00, 0x02, 0x56, 0x50, 0x38, 0x4c,
	0x0f, 0x00, 0x00, 0x00, 0x2f, 0x03, 0xc0, 0x00, 0x00, 0x07, 0x10, 0xfd,
	0x8f, 0xfe, 0x07, 0x22, 0xa2, 0xff, 0x01, 0x00, 0x41, 0x4e, 0x4d, 0x46,
	0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00,
	0x00, 0x03, 0x00, 0x00, 0x64, 0x00, 0x00, 0x00, 0x56, 0x50, 0x38, 0x4c,
	0x0f, 0x00, 0x00, 0x00, 0x2f, 0x03, 0xc0, 0x00, 0x00, 0x07, 0x10, 0xd1,
	0xff, 0xfe, 0x07, 0x22, 0xa2, 0xff, 0x01, 0x00,
}

// picture returns an image of width by height, opaque or with its left half transparent.
func picture(width, height int, opaque bool) *image.NRGBA {
	img := image.NewNRGBA(image.Rect(0, 0, width, height))
	for y := range height {
		for x := range width {
			alpha := uint8(255)
			if !opaque && x < width/2 {
				alpha = 0
			}
			img.SetNRGBA(x, y, color.NRGBA{R: uint8(x), G: uint8(y), B: 90, A: alpha}) //nolint:gosec // a color
		}
	}
	return img
}

func encodePNG(t testing.TB, img image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	require.NoError(t, png.Encode(&b, img))
	return b.Bytes()
}

func encodeJPEG(t testing.TB, img image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	require.NoError(t, jpeg.Encode(&b, img, nil))
	return b.Bytes()
}

func encodeGIF(t testing.TB, img image.Image) []byte {
	t.Helper()
	var b bytes.Buffer
	require.NoError(t, gif.Encode(&b, img, nil))
	return b.Bytes()
}

func attached(mediaType string, data []byte) *hubloov1.ImageAttachment {
	return &hubloov1.ImageAttachment{MediaType: mediaType, Data: data}
}

func TestCheckTakesEveryFormat(t *testing.T) {
	small := picture(8, 6, true)
	images := []*hubloov1.ImageAttachment{
		attached("image/png", encodePNG(t, small)),
		attached("image/jpeg", encodeJPEG(t, small)),
		attached("image/gif", encodeGIF(t, small)),
		attached("image/webp", webp),
		attached("image/png", encodePNG(t, picture(attachment.MaxSide, 10, true))),
	}

	assert.NoError(t, attachment.Check(images))
	assert.NoError(t, attachment.Check(nil))
}

func TestCheckRefuses(t *testing.T) {
	small := encodePNG(t, picture(8, 6, true))
	tooMany := make([]*hubloov1.ImageAttachment, attachment.MaxImages+1)
	for i := range tooMany {
		tooMany[i] = attached("image/png", small)
	}
	heavy := make([]byte, attachment.MaxBytes+1)
	copy(heavy, small)
	almost := make([]byte, attachment.MaxBytes)
	copy(almost, small)
	tests := map[string]struct {
		images []*hubloov1.ImageAttachment
		reason string
	}{
		"too many images": {tooMany, "at most 20 images"},
		"a heavy image":   {[]*hubloov1.ImageAttachment{attached("image/png", heavy)}, "image 1 weighs more"},
		"heavy together": {
			[]*hubloov1.ImageAttachment{
				attached("image/png", almost), attached("image/png", almost), attached("image/png", almost),
				attached("image/png", almost), attached("image/png", almost),
			},
			"weigh more than",
		},
		"another type": {[]*hubloov1.ImageAttachment{attached("image/heic", small)}, "image 1 is not a PNG"},
		"another format than its type": {
			[]*hubloov1.ImageAttachment{attached("image/png", small), attached("image/jpeg", small)},
			"image 2 does not read as its media type",
		},
		"no image at all": {[]*hubloov1.ImageAttachment{attached("image/png", []byte("hello"))}, "does not read"},
		"too wide": {
			[]*hubloov1.ImageAttachment{attached("image/png", encodePNG(t, picture(attachment.MaxSide+1, 2, true)))},
			"more than 2000 pixels on a side",
		},
		"too tall": {
			[]*hubloov1.ImageAttachment{attached("image/png", encodePNG(t, picture(2, attachment.MaxSide+1, true)))},
			"more than 2000 pixels on a side",
		},
	}
	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			err := attachment.Check(tt.images)

			require.ErrorIs(t, err, attachment.ErrInvalidImage)
			assert.Contains(t, err.Error(), tt.reason)
		})
	}
}

func decoded(t *testing.T, p *hubloov1.ImagePreview) (image.Image, string) {
	t.Helper()
	img, format, err := image.Decode(bytes.NewReader(p.GetData()))
	require.NoError(t, err)
	return img, format
}

func TestPreviewOfAnOpaqueImageIsAJPEGWithinItsSide(t *testing.T) {
	p, err := attachment.Preview("image/png", encodePNG(t, picture(1600, 900, true)))

	require.NoError(t, err)
	assert.Equal(t, "image/jpeg", p.GetMediaType())
	assert.Equal(t, int32(1600), p.GetWidth())
	assert.Equal(t, int32(900), p.GetHeight())
	img, format := decoded(t, p)
	assert.Equal(t, "jpeg", format)
	assert.Equal(t, image.Pt(attachment.PreviewSide, 216), img.Bounds().Size())
}

func TestPreviewOfATallImageKeepsItsProportions(t *testing.T) {
	p, err := attachment.Preview("image/jpeg", encodeJPEG(t, picture(300, 1200, true)))

	require.NoError(t, err)
	img, _ := decoded(t, p)
	assert.Equal(t, image.Pt(96, attachment.PreviewSide), img.Bounds().Size())
}

func TestPreviewOfATransparentImageIsAPNG(t *testing.T) {
	p, err := attachment.Preview("image/png", encodePNG(t, picture(800, 400, false)))

	require.NoError(t, err)
	assert.Equal(t, "image/png", p.GetMediaType())
	img, format := decoded(t, p)
	assert.Equal(t, "png", format)
	assert.Equal(t, image.Pt(attachment.PreviewSide, 192), img.Bounds().Size())
	_, _, _, alpha := img.At(0, 0).RGBA()
	assert.Zero(t, alpha)
}

// window returns a screenshot of a window of width by height: a photo with a little grain inside,
// and the margin of its shadow, transparent at the edges.
func window(width, height int) *image.NRGBA {
	img := image.NewNRGBA(image.Rect(0, 0, width, height))
	margin := width / 12
	seed := uint32(11)
	clamp := func(v int) uint8 { return uint8(max(0, min(255, v))) } //nolint:gosec // clamped
	for y := range height {
		for x := range width {
			if x < margin || x >= width-margin || y < margin || y >= height-margin {
				d := min(x, width-1-x, y, height-1-y)
				img.SetNRGBA(x, y, color.NRGBA{A: uint8(d * 60 / margin)}) //nolint:gosec // under 60
				continue
			}
			seed = seed*1664525 + 1013904223
			grain := int(seed>>24)%33 - 16
			img.SetNRGBA(x, y, color.NRGBA{
				R: clamp(60 + x*120/width + grain), G: clamp(90 + y*100/height + grain),
				B: clamp(160 - x*60/width + grain), A: 255,
			})
		}
	}
	return img
}

func TestPreviewOfATransparentScreenshotStaysAPNGDrawnSmaller(t *testing.T) {
	// Its PNG weighs about 88 KB at 384 pixels, 60 KB at 320.
	p, err := attachment.Preview("image/png", encodePNG(t, window(1200, 900)))

	require.NoError(t, err)
	assert.Equal(t, "image/png", p.GetMediaType())
	assert.LessOrEqual(t, len(p.GetData()), attachment.MaxPNGPreview)
	assert.Equal(t, int32(1200), p.GetWidth())
	img, format := decoded(t, p)
	assert.Equal(t, "png", format)
	assert.Equal(t, image.Pt(320, 240), img.Bounds().Size())
	_, _, _, alpha := img.At(0, 0).RGBA()
	assert.Zero(t, alpha, "the edge of the shadow stays transparent")
}

func TestPreviewOfATransparentImageTooHeavyInPNGIsFlattenedInJPEG(t *testing.T) {
	// Noise half transparent: its PNG preview weighs far more than MaxPNGPreview.
	img := image.NewNRGBA(image.Rect(0, 0, 600, 600))
	seed := uint32(7)
	for i := range img.Pix {
		seed = seed*1664525 + 1013904223
		img.Pix[i] = uint8(seed >> 24) //nolint:gosec // a byte of noise
	}
	for y := range 600 {
		for x := range 300 {
			img.SetNRGBA(x, y, color.NRGBA{})
		}
	}

	p, err := attachment.Preview("image/png", encodePNG(t, img))

	require.NoError(t, err)
	assert.Equal(t, "image/jpeg", p.GetMediaType())
	assert.LessOrEqual(t, len(p.GetData()), 3*attachment.MaxPNGPreview, "a JPEG of noise stays a few dozen kilobytes")
	preview, format := decoded(t, p)
	assert.Equal(t, "jpeg", format)
	assert.Equal(t, image.Pt(attachment.PreviewSide, attachment.PreviewSide), preview.Bounds().Size())
	// The transparent half shows the matte.
	r, g, b, _ := preview.At(10, 10).RGBA()
	mr, mg, mb, _ := attachment.Matte.RGBA()
	assert.InDelta(t, mr>>8, r>>8, 8)
	assert.InDelta(t, mg>>8, g>>8, 8)
	assert.InDelta(t, mb>>8, b>>8, 8)
}

func TestPreviewOfASmallImageIsNeverLarger(t *testing.T) {
	for mediaType, data := range map[string][]byte{
		"image/gif":  encodeGIF(t, picture(20, 10, true)),
		"image/webp": webp,
	} {
		t.Run(mediaType, func(t *testing.T) {
			p, err := attachment.Preview(mediaType, data)

			require.NoError(t, err)
			img, _ := decoded(t, p)
			assert.Equal(t, image.Pt(int(p.GetWidth()), int(p.GetHeight())), img.Bounds().Size())
		})
	}
}

func TestPreviewRefuses(t *testing.T) {
	huge := encodePNG(t, image.NewGray(image.Rect(0, 0, 8001, 1)))
	tests := map[string]struct {
		mediaType string
		data      []byte
	}{
		"another type":       {"image/tiff", encodePNG(t, picture(4, 4, true))},
		"another format":     {"image/gif", encodePNG(t, picture(4, 4, true))},
		"larger than taken":  {"image/png", huge},
		"a broken body":      {"image/png", encodePNG(t, picture(64, 64, true))[:60]},
		"bytes of no format": {"image/webp", []byte("RIFF")},
		"an animated WebP":   {"image/webp", animatedWebP},
	}
	for name, tt := range tests {
		t.Run(name, func(t *testing.T) {
			_, err := attachment.Preview(tt.mediaType, tt.data)

			assert.ErrorIs(t, err, attachment.ErrInvalidImage)
		})
	}
}

func BenchmarkPreviewOfAScreenshot(b *testing.B) {
	data := encodePNG(b, picture(attachment.MaxSide, 1250, true))
	for b.Loop() {
		if _, err := attachment.Preview("image/png", data); err != nil {
			b.Fatal(err)
		}
	}
}
