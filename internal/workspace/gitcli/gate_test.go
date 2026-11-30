package gitcli

import (
	"context"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/workspace"
)

var errTimedOut = fmt.Errorf("git status: %w", workspace.ErrGitTimeout)

func TestTheBackoffOfAFolderDoublesUpToItsCapAndResetsOnAnAnswer(t *testing.T) {
	g := newGates(2 * time.Minute)
	for _, want := range []time.Duration{2 * time.Minute, 4 * time.Minute, maxBackoff, maxBackoff} {
		release, err := g.enter(t.Context(), "/repo")
		require.NoError(t, err)
		release(errTimedOut)
		assert.Equal(t, want, g.byDir["/repo"].backoff)
		g.byDir["/repo"].until = time.Now()
	}

	release, err := g.enter(t.Context(), "/repo")
	require.NoError(t, err)
	release(errors.New("exit 128"))

	assert.Empty(t, g.byDir)
}

func TestAFolderBackingOffRefusesGitAtOnce(t *testing.T) {
	g := newGates(time.Hour)
	release, err := g.enter(t.Context(), "/repo")
	require.NoError(t, err)
	release(errTimedOut)

	_, err = g.enter(t.Context(), "/repo/")

	require.ErrorIs(t, err, workspace.ErrGitTimeout)
	_, err = g.enter(t.Context(), "/other")
	require.NoError(t, err)
}

func TestACallCutShortKeepsTheBackoff(t *testing.T) {
	g := newGates(time.Minute)
	release, err := g.enter(t.Context(), "/repo")
	require.NoError(t, err)
	release(errTimedOut)
	g.byDir["/repo"].until = time.Now()

	release, err = g.enter(t.Context(), "/repo")
	require.NoError(t, err)
	release(fmt.Errorf("git status: %w", context.Canceled))

	assert.Equal(t, time.Minute, g.byDir["/repo"].backoff)
}

func TestACallWaitingForItsTurnStopsWithItsContext(t *testing.T) {
	g := newGates(time.Hour)
	release, err := g.enter(t.Context(), "/repo")
	require.NoError(t, err)
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Millisecond)
	defer cancel()

	_, err = g.enter(ctx, "/repo")

	require.ErrorIs(t, err, context.DeadlineExceeded)
	release(nil)
	assert.Empty(t, g.byDir)
}

func TestACallThatWaitedBehindATimeoutBacksOffToo(t *testing.T) {
	g := newGates(time.Hour)
	release, err := g.enter(t.Context(), "/repo")
	require.NoError(t, err)
	waited := make(chan error, 1)
	go func() {
		_, err := g.enter(t.Context(), "/repo")
		waited <- err
	}()
	require.Eventually(t, func() bool {
		g.mu.Lock()
		defer g.mu.Unlock()
		return g.byDir["/repo"].users == 2
	}, time.Second, time.Millisecond)

	release(errTimedOut)

	require.ErrorIs(t, <-waited, workspace.ErrGitTimeout)
}

func TestAFolderWhoseTimeoutIsLongPastIsForgotten(t *testing.T) {
	g := newGates(time.Minute)
	release, err := g.enter(t.Context(), "/repo")
	require.NoError(t, err)
	release(errTimedOut)
	g.byDir["/repo"].until = time.Now().Add(-time.Minute)

	release, err = g.enter(t.Context(), "/other")
	require.NoError(t, err)

	assert.Contains(t, g.byDir, "/repo", "a timeout just past is kept, for the next one to wait longer")
	release(nil)
	g.byDir["/repo"].until = time.Now().Add(-maxBackoff - time.Minute)
	_, err = g.enter(t.Context(), "/other")
	require.NoError(t, err)
	assert.NotContains(t, g.byDir, "/repo")
}

func TestALookAtTheFilesThatHangsIsBounded(t *testing.T) {
	release := make(chan struct{})
	defer close(release)
	hang := func() bool { <-release; return true }

	_, err := bounded(t.Context(), 10*time.Millisecond, "look at /repo", hang)
	require.ErrorIs(t, err, workspace.ErrGitTimeout)

	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	_, err = bounded(ctx, time.Hour, "look at /repo", hang)
	require.ErrorIs(t, err, context.Canceled)
	require.NotErrorIs(t, err, workspace.ErrGitTimeout)
}
