// Package frame reads and writes length-prefixed frames: each frame is the length of its payload,
// four bytes big-endian, then the payload. The service and the runner talk in these frames on the
// stdin and the stdout of the runner.
package frame

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
)

// MaxSize is the largest payload a frame carries: 64 MiB, far above any message of a session, and
// the same limit as the runner so that both sides refuse the same frames.
const MaxSize = 64 * 1024 * 1024

const headerSize = 4

// ErrTooLarge is returned for a payload, or a frame header, over MaxSize.
var ErrTooLarge = errors.New("FRAME_TOO_LARGE")

// Encode returns the frame carrying payload.
func Encode(payload []byte) ([]byte, error) {
	if len(payload) > MaxSize {
		return nil, fmt.Errorf("encode a frame of %d bytes: %w", len(payload), ErrTooLarge)
	}
	buf := make([]byte, headerSize+len(payload))
	binary.BigEndian.PutUint32(buf, uint32(len(payload))) //nolint:gosec // bounded by MaxSize above
	copy(buf[headerSize:], payload)
	return buf, nil
}

// Write writes the frame carrying payload to w in a single write, so that frames written by
// writers that take turns never interleave.
func Write(w io.Writer, payload []byte) error {
	buf, err := Encode(payload)
	if err != nil {
		return err
	}
	if _, err := w.Write(buf); err != nil {
		return fmt.Errorf("write a frame: %w", err)
	}
	return nil
}

// Read reads the payload of the next frame of r. It returns io.EOF when r ends cleanly between two
// frames, and io.ErrUnexpectedEOF when it ends inside one.
func Read(r io.Reader) ([]byte, error) {
	var header [headerSize]byte
	if _, err := io.ReadFull(r, header[:]); err != nil {
		if errors.Is(err, io.EOF) {
			return nil, io.EOF
		}
		return nil, fmt.Errorf("read the header of a frame: %w", err)
	}
	size := binary.BigEndian.Uint32(header[:])
	if size > MaxSize {
		return nil, fmt.Errorf("read a frame of %d bytes: %w", size, ErrTooLarge)
	}
	payload := make([]byte, size)
	if _, err := io.ReadFull(r, payload); err != nil {
		if errors.Is(err, io.EOF) {
			err = io.ErrUnexpectedEOF
		}
		return nil, fmt.Errorf("read the payload of a frame: %w", err)
	}
	return payload, nil
}
