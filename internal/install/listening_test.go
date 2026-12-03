package install_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/install"
)

func shortly(t *testing.T) context.Context {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	t.Cleanup(cancel)
	return ctx
}

func TestWaitListeningReadsOnlyWhatComesAfterTheMark(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")
	appendLog(t, path, socketLine, networkLine)

	_, err := install.WaitListening(shortly(t), path, false, func() {})

	require.ErrorIs(t, err, install.ErrNotStarted)
}

func TestWaitListeningWaitsForTheNetworkListener(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")

	_, err := install.WaitListening(shortly(t), path, true, func() { appendLog(t, path, socketLine) })

	require.ErrorIs(t, err, install.ErrNotStarted)
}

func TestWaitListeningSkipsWhatIsNotALineOfListening(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")

	addresses, err := install.WaitListening(shortly(t), path, false, func() {
		appendLog(t, path, "not json", `{"message":"listening"}`, `{"message":"started","address":"unix:/x"}`, socketLine)
	})

	require.NoError(t, err)
	assert.Equal(t, []string{"unix:/data/hubloo.sock"}, addresses)
}

func TestWaitListeningIgnoresTheErrorOfTheOldProcess(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")

	addresses, err := install.WaitListening(shortly(t), path, false, func() {
		appendLog(t, path, "hubloo: stop the service: stop the server: context deadline exceeded", startingLine, socketLine)
	})

	require.NoError(t, err)
	assert.Equal(t, []string{"unix:/data/hubloo.sock"}, addresses)
}

func TestWaitListeningFailsOnTheErrorOfANewProcess(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")

	_, err := install.WaitListening(shortly(t), path, false, func() {
		appendLog(t, path, startingLine, "hubloo: another hubloo service is running (SERVICE_RUNNING)")
	})

	require.ErrorIs(t, err, install.ErrNotStarted)
	assert.Contains(t, err.Error(), "the service could not start: another hubloo service is running")
}

func TestWaitListeningForgetsTheListenersOfAnEarlierProcess(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")

	_, err := install.WaitListening(shortly(t), path, true, func() {
		appendLog(t, path, startingLine, networkLine, startingLine, socketLine)
	})

	require.ErrorIs(t, err, install.ErrNotStarted, "the network listener of the process that started again is awaited")
}

func TestWaitListeningWaitsForTheEndOfALine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")

	_, err := install.WaitListening(shortly(t), path, false, func() {
		require.NoError(t, os.WriteFile(path, []byte(socketLine), 0o600))
	})

	require.ErrorIs(t, err, install.ErrNotStarted)
}

func TestWaitListeningFollowsALogMovedAside(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")
	appendLog(t, path, `{"message":"an older run, longer than what comes next"}`)

	addresses, err := install.WaitListening(shortly(t), path, false, func() {
		require.NoError(t, os.Rename(path, path+".1"))
		appendLog(t, path, socketLine)
	})

	require.NoError(t, err)
	assert.Equal(t, []string{"unix:/data/hubloo.sock"}, addresses)
}

func TestWaitListeningReadsALogTruncatedInPlace(t *testing.T) {
	path := filepath.Join(t.TempDir(), "hubloo.log")
	appendLog(t, path, `{"message":"an older run, longer than what comes next"}`, socketLine, networkLine)

	addresses, err := install.WaitListening(shortly(t), path, false, func() {
		require.NoError(t, os.WriteFile(path, []byte(socketLine+"\n"), 0o600))
	})

	require.NoError(t, err)
	assert.Equal(t, []string{"unix:/data/hubloo.sock"}, addresses)
}

func TestWaitListeningFailsOnALogItCannotRead(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "logs")
	require.NoError(t, os.Mkdir(dir, 0o700))
	path := filepath.Join(dir, "hubloo.log")

	_, err := install.WaitListening(shortly(t), path, false, func() {
		require.NoError(t, os.Mkdir(path, 0o700))
	})

	require.ErrorContains(t, err, "read the log")
}

func TestWaitListeningFailsOnALogItCannotMark(t *testing.T) {
	locked := filepath.Join(t.TempDir(), "locked")
	require.NoError(t, os.Mkdir(locked, 0o700))
	require.NoError(t, os.Chmod(locked, 0o000))
	t.Cleanup(func() { _ = os.Chmod(locked, 0o700) })

	_, err := install.WaitListening(shortly(t), filepath.Join(locked, "hubloo.log"), false, func() {})

	require.ErrorContains(t, err, "read the log")
}
