package session

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
)

func TestResolveWithinKeepsTheFolderGivenPastItsTime(t *testing.T) {
	stalled := make(chan struct{})
	t.Cleanup(func() { close(stalled) })
	sleeping := func(string) string { <-stalled; return "/resolved" }

	got, ok := resolveWithin(t.Context(), "/mnt/asleep", time.Millisecond, sleeping)

	assert.False(t, ok)
	assert.Equal(t, "/mnt/asleep", got)
}

func TestResolveWithinStopsWithItsContext(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	got, ok := resolveWithin(ctx, "/mnt/asleep", time.Hour, func(string) string { return "/resolved" })

	assert.False(t, ok)
	assert.Equal(t, "/mnt/asleep", got)
}

func TestResolveWithinAnswersInTime(t *testing.T) {
	got, ok := resolveWithin(t.Context(), "/tmp/x", time.Hour, func(string) string { return "/private/tmp/x" })
	none, noneOK := resolveWithin(t.Context(), "", time.Hour, func(string) string { return "." })

	assert.True(t, ok)
	assert.Equal(t, "/private/tmp/x", got)
	assert.True(t, noneOK)
	assert.Empty(t, none)
}
