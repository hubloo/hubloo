package card_test

import (
	"bytes"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/color"
	"image/gif"
	"image/png"
	"slices"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
)

// tiffOf is a TIFF structure in order whose first directory holds the orientation o, of the type
// kind (3 for a SHORT).
func tiffOf(order binary.ByteOrder, kind, o uint16) []byte {
	b := make([]byte, 26)
	copy(b, "MM\x00*")
	if order == binary.LittleEndian {
		copy(b, "II*\x00")
	}
	order.PutUint32(b[4:], 8)
	order.PutUint16(b[8:], 1)
	order.PutUint16(b[10:], 0x0112)
	order.PutUint16(b[12:], kind)
	order.PutUint32(b[14:], 1)
	order.PutUint16(b[18:], o)
	return b
}

// jpegOf is a JPEG of 4 by 2 stored pixels whose APP1 segment holds exif.
func jpegOf(t *testing.T, exif []byte) []byte {
	t.Helper()
	data := kindtest.JPEG(t, 4, 2, 0)
	segment := binary.BigEndian.AppendUint16([]byte{0xFF, 0xE1}, uint16(len(exif)+2))
	return slices.Concat(data[:2], segment, exif, data[2:])
}

// pngOf is a PNG of 4 by 2 stored pixels with a chunk of kind holding body, before its pixels or,
// when late, after them.
func pngOf(t *testing.T, kind string, body []byte, late bool) []byte {
	t.Helper()
	var buf bytes.Buffer
	require.NoError(t, png.Encode(&buf, image.NewGray(image.Rect(0, 0, 4, 2))))
	data := buf.Bytes()
	chunk := binary.BigEndian.AppendUint32(nil, uint32(len(body)))
	chunk = append(append(chunk, kind...), body...)
	chunk = binary.BigEndian.AppendUint32(chunk, crc32.ChecksumIEEE(chunk[4:]))
	at := bytes.Index(data, []byte("IDAT")) - 4
	if late {
		at = bytes.Index(data, []byte("IEND")) - 4
	}
	return slices.Concat(data[:at], chunk, data[at:])
}

// webpOf is a WebP of 4 by 2 pixels whose VP8X header announces EXIF data when announced, with an
// EXIF chunk holding body.
func webpOf(announced bool, body []byte) []byte {
	vp8x := []byte{0, 0, 0, 0, 3, 0, 0, 1, 0, 0}
	if announced {
		vp8x[0] = 1 << 3
	}
	chunk := func(kind string, b []byte) []byte {
		c := binary.LittleEndian.AppendUint32([]byte(kind), uint32(len(b)))
		c = append(c, b...)
		if len(b)%2 == 1 {
			c = append(c, 0)
		}
		return c
	}
	chunks := slices.Concat([]byte("WEBP"), chunk("VP8X", vp8x), chunk("EXIF", body))
	return slices.Concat([]byte("RIFF"), binary.LittleEndian.AppendUint32(nil, uint32(len(chunks))), chunks)
}

func TestImageSizeTurnsAJPEGItsOrientationTurnsAQuarter(t *testing.T) {
	for o, turned := range map[uint16]bool{1: false, 2: false, 3: false, 4: false, 5: true, 6: true, 7: true, 8: true} {
		width, height := card.ImageSize(kindtest.JPEG(t, 4, 2, o))

		if turned {
			assert.Equal(t, [2]int32{2, 4}, [2]int32{width, height}, "orientation %d", o)
		} else {
			assert.Equal(t, [2]int32{4, 2}, [2]int32{width, height}, "orientation %d", o)
		}
	}
}

func TestImageSizeReadsTheOrientationWhereTheAppReadsIt(t *testing.T) {
	exif := func(tiff []byte) []byte { return append([]byte("Exif\x00\x00"), tiff...) }
	six := tiffOf(binary.BigEndian, 3, 6)
	cases := map[string]struct {
		data   []byte
		turned bool
	}{
		"a JPEG in little-endian order":          {jpegOf(t, exif(tiffOf(binary.LittleEndian, 3, 8))), true},
		"a JPEG whose orientation is no SHORT":   {jpegOf(t, exif(tiffOf(binary.BigEndian, 4, 6))), false},
		"a JPEG whose orientation is unknown":    {jpegOf(t, exif(tiffOf(binary.BigEndian, 3, 9))), false},
		"a JPEG whose APP1 holds no EXIF":        {jpegOf(t, append([]byte("http://ns.adobe.com/xap/1.0/\x00"), six...)), false},
		"a JPEG of a broken TIFF":                {jpegOf(t, exif([]byte("MM\x00*\x00\x00\x00\x40"))), false},
		"a JPEG of no TIFF":                      {jpegOf(t, exif([]byte("XX\x00*\x00\x00\x00\x08"))), false},
		"a PNG whose eXIf comes first":           {pngOf(t, "eXIf", six, false), true},
		"a PNG whose eXIf follows its pixels":    {pngOf(t, "eXIf", six, true), false},
		"a PNG whose eXIf opens as a JPEG":       {pngOf(t, "eXIf", exif(six), false), false},
		"a PNG of another chunk first":           {pngOf(t, "tEXt", []byte("Comment\x00turned"), false), false},
		"a WebP that announces its EXIF":         {webpOf(true, six), true},
		"a WebP whose EXIF opens as a JPEG":      {webpOf(true, exif(six)), true},
		"a WebP that does not announce its EXIF": {webpOf(false, six), false},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			width, height := card.ImageSize(c.data)

			if c.turned {
				assert.Equal(t, [2]int32{2, 4}, [2]int32{width, height})
			} else {
				assert.Equal(t, [2]int32{4, 2}, [2]int32{width, height})
			}
		})
	}
}

func TestImageSizeOfAGIFOrOfNoImage(t *testing.T) {
	var buf bytes.Buffer
	require.NoError(t, gif.Encode(&buf, image.NewPaletted(image.Rect(0, 0, 3, 5), color.Palette{color.Black}), nil))

	width, height := card.ImageSize(buf.Bytes())
	assert.Equal(t, [2]int32{3, 5}, [2]int32{width, height})
	width, height = card.ImageSize([]byte("%PDF-1.7"))
	assert.Equal(t, [2]int32{0, 0}, [2]int32{width, height})
}

func TestImageSizeOfACutFileNeverFails(t *testing.T) {
	six := tiffOf(binary.LittleEndian, 3, 6)
	for _, data := range [][]byte{
		kindtest.JPEG(t, 4, 2, 6), pngOf(t, "eXIf", six, false), webpOf(true, six),
	} {
		for n := range len(data) {
			assert.NotPanics(t, func() { card.ImageSize(data[:n]) })
		}
	}
}
