package claudecode

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
)

// readBufferSize is what the reader holds at once; longer lines are gathered piece by piece up to
// the maximum size of a line.
const readBufferSize = 64 << 10

// ctxCheckEvery is how many lines go by between two checks of the context, which costs a lock.
const ctxCheckEvery = 256

// lineReader yields the complete lines of a conversation file from an offset, so that a file can
// be read again from where a previous read stopped. A last line without its newline is still
// being written: it is left for the next read.
type lineReader struct {
	reader  *bufio.Reader
	maxLine int
	offset  int64
	line    []byte
	// tooLong counts the lines dropped for exceeding maxLine.
	tooLong int
	lines   int
}

func newLineReader(r io.Reader, offset int64, maxLine int) *lineReader {
	return &lineReader{reader: bufio.NewReaderSize(r, readBufferSize), maxLine: maxLine, offset: offset}
}

// next returns the next complete line without its newline, io.EOF once none is left, or the error
// of ctx.
func (l *lineReader) next(ctx context.Context) ([]byte, error) {
	for {
		l.lines++
		if l.lines%ctxCheckEvery == 0 {
			if err := ctx.Err(); err != nil {
				return nil, fmt.Errorf("read the conversation: %w", err)
			}
		}
		line, size, complete, err := l.read()
		if err != nil {
			return nil, err
		}
		if !complete {
			return nil, io.EOF
		}
		l.offset += int64(size)
		if line == nil {
			l.tooLong++
			continue
		}
		return bytes.TrimRight(line, "\r"), nil
	}
}

// read gathers one line. It returns nil for a line longer than maxLine, whose bytes are still
// counted in size, and complete false when the input ends before the newline.
func (l *lineReader) read() (line []byte, size int, complete bool, err error) {
	l.line = l.line[:0]
	dropped := false
	for {
		chunk, err := l.reader.ReadSlice('\n')
		size += len(chunk)
		if !dropped {
			if len(l.line)+len(chunk) > l.maxLine+1 {
				dropped, l.line = true, l.line[:0]
			} else {
				l.line = append(l.line, chunk...)
			}
		}
		switch {
		case err == nil:
			if dropped {
				return nil, size, true, nil
			}
			return l.line[:len(l.line)-1], size, true, nil
		case errors.Is(err, bufio.ErrBufferFull):
			continue
		case errors.Is(err, io.EOF):
			return nil, size, false, nil
		default:
			return nil, size, false, fmt.Errorf("read the conversation: %w", err)
		}
	}
}
