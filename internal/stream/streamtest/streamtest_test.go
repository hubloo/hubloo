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

func TestSourceNumbersTheEventsOfEachUserAndPagesThem(t *testing.T) {
	source := streamtest.NewSource()
	var _ stream.EventSource = source
	for _, userID := range []string{"usr_a", "usr_b", "usr_a", "usr_a"} {
		source.Append(userID)
	}

	first, err := source.After(t.Context(), "usr_a", 0, 2)
	require.NoError(t, err)
	rest, err := source.After(t.Context(), "usr_a", 2, 10)
	require.NoError(t, err)
	cursor, err := source.Cursor(t.Context(), "usr_b")
	require.NoError(t, err)

	require.Len(t, first, 2)
	assert.Equal(t, []int64{1, 2}, []int64{first[0].GetSeq(), first[1].GetSeq()})
	require.Len(t, rest, 1)
	assert.Equal(t, int64(3), rest[0].GetSeq())
	assert.Equal(t, int64(1), cursor)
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
