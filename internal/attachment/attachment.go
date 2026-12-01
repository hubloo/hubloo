// Package attachment checks the images a message of the user gives the agent, and makes the small
// previews the conversation keeps of them in their place.
package attachment

import (
	"bytes"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	_ "image/gif" // registers the GIF format with image.Decode
	"image/jpeg"
	"image/png"

	xdraw "golang.org/x/image/draw"
	_ "golang.org/x/image/webp" // registers the WebP format with image.Decode

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// The limits of the images of a message. The model takes an image of at most 5 MB in base64, so
// 3.75 MB as it is, and of at most 2,000 pixels on each side once its request holds more than 20
// images, which a long conversation of an agent reaches: an image within both is taken as it is,
// whatever the conversation holds.
const (
	// MaxImages is the most images a message carries.
	MaxImages = 20
	// MaxBytes is the most bytes an image weighs.
	MaxBytes = 3_932_160
	// MaxTotalBytes is the most bytes the images of a message weigh together.
	MaxTotalBytes = 15 << 20
	// MaxSide is the most pixels an image has on each side.
	MaxSide = 2000
	// PreviewSide is the most pixels a preview has on its long edge.
	PreviewSide = 384
)

// The limits of an image a preview is made of. The images of the history of the executor may be
// as large as the model takes, 8,000 pixels on each side; the decoding of anything larger, or of a
// file that claims to be, could hold the memory of the service.
const (
	maxSourceSide   = 8000
	maxSourcePixels = 40_000_000
)

// previewQuality is the quality of a preview in JPEG: small, and sharp enough for a thumbnail.
const previewQuality = 80

// MaxPNGPreview is the most bytes a preview in PNG weighs: every item of the conversation is read
// and synced with its previews. A transparent image keeps its transparency in a PNG drawn smaller,
// down to the smallest of pngSides; only one still heavier, such as noise, is flattened onto Matte
// and kept in JPEG.
const MaxPNGPreview = 64 << 10

// pngSides are the long edges a transparent preview is tried at in PNG, the largest first. The app
// draws a thumbnail from at most 320 pixels, so a preview of 320 shows as one of 384.
var pngSides = []int{PreviewSide, 320, 256}

// Matte is what a transparent image too heavy in PNG at every side is flattened onto: a mid grey,
// which reads on the card and on the bubble of either appearance.
var Matte = color.Gray{Y: 0x80}

// ErrInvalidImage is returned for an image a message cannot carry; its text says which rule it
// breaks, never what the image holds.
var ErrInvalidImage = errors.New("INVALID_IMAGE")

// formats maps the media types a message carries to the formats image.DecodeConfig reads in them.
var formats = map[string]string{
	"image/png":  "png",
	"image/jpeg": "jpeg",
	"image/gif":  "gif",
	"image/webp": "webp",
}

// Check tells whether the images of a message are within the limits the model takes: their
// number, their weight, each and together, their media type, which their bytes must match, and
// their size.
func Check(images []*hubloov1.ImageAttachment) error {
	if len(images) > MaxImages {
		return fmt.Errorf("%w: a message carries at most %d images", ErrInvalidImage, MaxImages)
	}
	total := 0
	for i, img := range images {
		n := i + 1
		data := img.GetData()
		if len(data) > MaxBytes {
			return fmt.Errorf("%w: image %d weighs more than %d bytes", ErrInvalidImage, n, MaxBytes)
		}
		total += len(data)
		if total > MaxTotalBytes {
			return fmt.Errorf("%w: the images of a message weigh more than %d bytes", ErrInvalidImage, MaxTotalBytes)
		}
		cfg, err := config(img.GetMediaType(), data)
		if err != nil {
			return fmt.Errorf("%w: image %d %w", ErrInvalidImage, n, err)
		}
		if cfg.Width > MaxSide || cfg.Height > MaxSide {
			return fmt.Errorf("%w: image %d has more than %d pixels on a side", ErrInvalidImage, n, MaxSide)
		}
	}
	return nil
}

// The reasons config refuses an image for.
var (
	errMediaType = errors.New("is not a PNG, JPEG, GIF or WebP image")
	errHeader    = errors.New("does not read as its media type")
)

// config reads the size of an image in its header, once its bytes are known to be of mediaType.
func config(mediaType string, data []byte) (image.Config, error) {
	format, ok := formats[mediaType]
	if !ok {
		return image.Config{}, errMediaType
	}
	cfg, got, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || got != format || cfg.Width <= 0 || cfg.Height <= 0 {
		return image.Config{}, errHeader
	}
	return cfg, nil
}

// Preview makes the preview of an image of mediaType: at most PreviewSide pixels on its long edge,
// never larger than the image, in JPEG, or in PNG when it has transparent pixels, smaller if need
// be to stay within MaxPNGPreview; the first frame of an animation. It refuses an image larger than
// the model takes.
func Preview(mediaType string, data []byte) (*hubloov1.ImagePreview, error) {
	cfg, err := config(mediaType, data)
	if err != nil {
		return nil, fmt.Errorf("%w: the image %w", ErrInvalidImage, err)
	}
	if cfg.Width > maxSourceSide || cfg.Height > maxSourceSide || cfg.Width*cfg.Height > maxSourcePixels {
		return nil, fmt.Errorf("%w: the image is too large for a preview", ErrInvalidImage)
	}
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, fmt.Errorf("%w: the image cannot be decoded", ErrInvalidImage)
	}
	preview := &hubloov1.ImagePreview{
		Width:  int32(cfg.Width),  //nolint:gosec // bounded by maxSourceSide
		Height: int32(cfg.Height), //nolint:gosec // bounded by maxSourceSide
	}
	preview.MediaType, preview.Data, err = encode(src, cfg)
	if err != nil {
		return nil, fmt.Errorf("encode the preview: %w", err)
	}
	return preview, nil
}

// encode encodes the preview of src: in JPEG when it is opaque; in PNG when it has transparent
// pixels, at the largest of pngSides that stays within MaxPNGPreview; in JPEG flattened onto Matte
// when none does.
func encode(src image.Image, cfg image.Config) (string, []byte, error) {
	img := scaled(src, cfg, PreviewSide)
	var out bytes.Buffer
	if !img.Opaque() {
		for _, side := range pngSides {
			small := img
			if side != PreviewSide {
				small = scaled(src, cfg, side)
			}
			out.Reset()
			if err := png.Encode(&out, small); err != nil {
				return "", nil, err //nolint:wrapcheck // Preview wraps it
			}
			if out.Len() <= MaxPNGPreview {
				return "image/png", out.Bytes(), nil
			}
		}
		flat := image.NewRGBA(img.Bounds())
		draw.Draw(flat, flat.Bounds(), image.NewUniform(Matte), image.Point{}, draw.Src)
		draw.Draw(flat, flat.Bounds(), img, img.Bounds().Min, draw.Over)
		img = flat
		out.Reset()
	}
	if err := jpeg.Encode(&out, img, &jpeg.Options{Quality: previewQuality}); err != nil {
		return "", nil, err //nolint:wrapcheck // Preview wraps it
	}
	return "image/jpeg", out.Bytes(), nil
}

// scaled draws src within side pixels on its long edge, never larger than it is.
func scaled(src image.Image, cfg image.Config, side int) *image.RGBA {
	width, height := fit(cfg.Width, cfg.Height, side)
	dst := image.NewRGBA(image.Rect(0, 0, width, height))
	if width == cfg.Width && height == cfg.Height {
		draw.Draw(dst, dst.Bounds(), src, src.Bounds().Min, draw.Src)
	} else {
		xdraw.BiLinear.Scale(dst, dst.Bounds(), src, src.Bounds(), xdraw.Src, nil)
	}
	return dst
}

// fit returns the size of an image of width by height within side pixels on its long edge, its
// proportions kept, at least a pixel on each side, never larger than the image.
func fit(width, height, side int) (int, int) {
	long := max(width, height)
	if long <= side {
		return width, height
	}
	return max(1, width*side/long), max(1, height*side/long)
}
