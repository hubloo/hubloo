package card

import (
	"bytes"
	"encoding/binary"
	"image"
	_ "image/gif"  // registers the GIF format with image.DecodeConfig
	_ "image/jpeg" // registers the JPEG format with image.DecodeConfig
	_ "image/png"  // registers the PNG format with image.DecodeConfig
	"math"

	_ "golang.org/x/image/webp" // registers the WebP format with image.DecodeConfig
)

// ImageSize returns the size in pixels of an image the service decodes (PNG, JPEG, GIF, WebP) as it
// shows, its EXIF orientation applied: an orientation of 5 to 8 turns it a quarter, which swaps its
// width and its height. It is zero for any other file. It reads the headers of the file, never its
// pixels, and takes the orientation where the app reads it: the first EXIF segment of a JPEG, an
// eXIf chunk of a PNG before its pixels, and the EXIF chunk of a WebP whose header announces it.
func ImageSize(data []byte) (width, height int32) {
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return 0, 0
	}
	if cfg.Width < 0 || cfg.Width > math.MaxInt32 || cfg.Height < 0 || cfg.Height > math.MaxInt32 {
		return 0, 0
	}
	width, height = int32(cfg.Width), int32(cfg.Height)
	if o := orientation(exifOf(format, data)); o >= 5 && o <= 8 {
		return height, width
	}
	return width, height
}

// exifOf returns the TIFF structure of the EXIF data of an image of format, nil for none.
func exifOf(format string, data []byte) []byte {
	switch format {
	case "jpeg":
		return jpegExif(data)
	case "png":
		return pngExif(data)
	case "webp":
		return webpExif(data)
	}
	return nil
}

// exifHeader opens the EXIF data of a JPEG, before its TIFF structure.
var exifHeader = []byte("Exif\x00\x00")

// jpegExif returns the TIFF structure of the first APP1 segment of a JPEG that holds EXIF data,
// among the segments before its pixels.
func jpegExif(data []byte) []byte {
	if len(data) < 2 || data[0] != 0xFF || data[1] != 0xD8 {
		return nil
	}
	at := 2
	for at+4 <= len(data) {
		if data[at] != 0xFF {
			return nil
		}
		switch marker := data[at+1]; {
		case marker == 0xFF:
			// A fill byte before a marker.
			at++
			continue
		case marker == 0x01 || marker >= 0xD0 && marker <= 0xD8:
			// A marker without a segment.
			at += 2
			continue
		case marker == 0xDA || marker == 0xD9:
			// The pixels start, or the image ends.
			return nil
		}
		size := int(binary.BigEndian.Uint16(data[at+2:]))
		if size < 2 || size > len(data)-at-2 {
			return nil
		}
		segment := data[at+4 : at+2+size]
		if data[at+1] == 0xE1 && bytes.HasPrefix(segment, exifHeader) {
			return segment[len(exifHeader):]
		}
		at += 2 + size
	}
	return nil
}

// pngSignature opens every PNG.
const pngSignature = "\x89PNG\r\n\x1a\n"

// pngExif returns the eXIf chunk of a PNG that comes before its pixels, a TIFF structure.
func pngExif(data []byte) []byte {
	if !bytes.HasPrefix(data, []byte(pngSignature)) {
		return nil
	}
	at := len(pngSignature)
	for at+8 <= len(data) {
		size := binary.BigEndian.Uint32(data[at:])
		kind := string(data[at+4 : at+8])
		if kind == "IDAT" || int64(size) > int64(len(data)-at-8) {
			return nil
		}
		if kind == "eXIf" {
			return data[at+8 : at+8+int(size)]
		}
		// The chunk, then its CRC.
		at += 8 + int(size) + 4
	}
	return nil
}

// webpExif returns the TIFF structure of the EXIF chunk of a WebP whose VP8X header says it holds
// one, with or without the header of the EXIF data of a JPEG.
func webpExif(data []byte) []byte {
	const (
		head    = 12 // RIFF, the size of the file and WEBP
		exifBit = 1 << 3
	)
	if len(data) < head+9 || string(data[:4]) != "RIFF" || string(data[8:head]) != "WEBP" ||
		string(data[head:head+4]) != "VP8X" || data[head+8]&exifBit == 0 {
		return nil
	}
	at := head
	for at+8 <= len(data) {
		size := binary.LittleEndian.Uint32(data[at+4:])
		if int64(size) > int64(len(data)-at-8) {
			return nil
		}
		if string(data[at:at+4]) == "EXIF" {
			return bytes.TrimPrefix(data[at+8:at+8+int(size)], exifHeader)
		}
		// The chunk, padded to an even size.
		at += 8 + int(size) + int(size&1)
	}
	return nil
}

// orientation returns the EXIF orientation of the first directory of the TIFF structure tiff, a
// SHORT from 1 to 8, or 0 when it gives none.
func orientation(tiff []byte) int {
	const (
		tagOrientation = 0x0112
		typeShort      = 3
		entrySize      = 12
	)
	if len(tiff) < 8 {
		return 0
	}
	var order binary.ByteOrder
	switch string(tiff[:4]) {
	case "II*\x00":
		order = binary.LittleEndian
	case "MM\x00*":
		order = binary.BigEndian
	default:
		return 0
	}
	directory := uint64(order.Uint32(tiff[4:]))
	if directory < 8 || directory+2 > uint64(len(tiff)) {
		return 0
	}
	entries := uint64(order.Uint16(tiff[directory:]))
	for i := range entries {
		at := directory + 2 + i*entrySize
		if at+entrySize > uint64(len(tiff)) {
			return 0
		}
		entry := tiff[at : at+entrySize]
		if order.Uint16(entry) != tagOrientation {
			continue
		}
		if order.Uint16(entry[2:]) != typeShort || order.Uint32(entry[4:]) != 1 {
			return 0
		}
		if o := int(order.Uint16(entry[8:])); o >= 1 && o <= 8 {
			return o
		}
		return 0
	}
	return 0
}
