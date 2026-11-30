package frame_test

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/pkg/kit/frame"
)

func TestWriteThenReadKeepsEveryPayload(t *testing.T) {
	var buf bytes.Buffer
	payloads := [][]byte{[]byte("hello"), {}, bytes.Repeat([]byte{7}, 70_000)}
	for _, p := range payloads {
		require.NoError(t, frame.Write(&buf, p))
	}

	for _, want := range payloads {
		got, err := frame.Read(&buf)
		require.NoError(t, err)
		assert.Equal(t, want, got)
	}
	_, err := frame.Read(&buf)
	assert.ErrorIs(t, err, io.EOF)
}

func TestEncodePrefixesTheLengthBigEndian(t *testing.T) {
	got, err := frame.Encode([]byte("abc"))

	require.NoError(t, err)
	assert.Equal(t, []byte{0, 0, 0, 3, 'a', 'b', 'c'}, got)
}

func TestEncodeRefusesAPayloadOverTheLimit(t *testing.T) {
	_, err := frame.Encode(make([]byte, frame.MaxSize+1))

	require.ErrorIs(t, err, frame.ErrTooLarge)
	assert.Equal(t, "FRAME_TOO_LARGE", frame.ErrTooLarge.Error())
	assert.ErrorIs(t, frame.Write(io.Discard, make([]byte, frame.MaxSize+1)), frame.ErrTooLarge)
}

func TestReadRefusesAHeaderOverTheLimit(t *testing.T) {
	header := binary.BigEndian.AppendUint32(nil, frame.MaxSize+1)

	_, err := frame.Read(bytes.NewReader(header))

	require.ErrorIs(t, err, frame.ErrTooLarge)
}

func TestReadReportsAStreamCutInsideAFrame(t *testing.T) {
	for name, data := range map[string][]byte{
		"header":  {0, 0},
		"payload": {0, 0, 0, 5, 'a', 'b'},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := frame.Read(bytes.NewReader(data))

			require.ErrorIs(t, err, io.ErrUnexpectedEOF)
		})
	}
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("broken pipe") }

func TestWriteReportsTheErrorOfTheWriter(t *testing.T) {
	err := frame.Write(failingWriter{}, []byte("x"))

	require.ErrorContains(t, err, "broken pipe")
}
