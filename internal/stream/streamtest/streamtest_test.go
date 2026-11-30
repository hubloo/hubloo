package streamtest_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/stream"
	"github.com/hubloo/hubloo/internal/stream/streamtest"
)

func TestSourcePassesTheContract(t *testing.T) {
	streamtest.RunEventSource(t, func(_ *testing.T, journal []string) stream.EventSource {
		source := streamtest.NewSource()
		for _, userID := range journal {
			source.Append(userID)
		}
		return source
	})
}

func TestSourceForgetsThePrunedEventsButKeepsItsCursor(t *testing.T) {
	source := streamtest.NewSource()
	for range 4 {
		source.Append("usr_a")
	}

	source.Prune("usr_a", 2)

	got, err := source.After(t.Context(), "usr_a", 0, 10)
	require.NoError(t, err)
	require.Len(t, got, 2)
	assert.Equal(t, int64(3), got[0].GetSeq())
	cursor, err := source.Cursor(t.Context(), "usr_a")
	require.NoError(t, err)
	assert.Equal(t, int64(4), cursor)
}

func TestSourceFailsWhenAsked(t *testing.T) {
	source := streamtest.NewSource()
	disk := errors.New("disk")

	source.FailAfter(disk)
	source.FailCursor(disk)

	_, err := source.After(t.Context(), "usr_a", 0, 1)
	require.ErrorIs(t, err, disk)
	_, err = source.Cursor(t.Context(), "usr_a")
	require.ErrorIs(t, err, disk)
}

func TestSourceCanBeSlow(t *testing.T) {
	source := streamtest.NewSource()
	source.Append("usr_a")
	source.SlowAfter(20 * time.Millisecond)

	start := time.Now()
	got, err := source.After(t.Context(), "usr_a", 0, 10)
	require.NoError(t, err)
	assert.Len(t, got, 1)
	assert.GreaterOrEqual(t, time.Since(start), 20*time.Millisecond)

	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	_, err = source.After(ctx, "usr_a", 0, 10)
	require.ErrorIs(t, err, context.Canceled)
}
