package claudecode_test

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/claudecode"
	"github.com/hubloo/hubloo/internal/history/historytest"
)

const interval = 10 * time.Millisecond

func newWatcher(dir string) history.Watcher {
	return claudecode.NewWatcherWithOptions(claudecode.Options{Dir: dir, Interval: interval, IdleInterval: interval}, zerolog.Nop())
}

func nextChange(t *testing.T, changes <-chan history.Change) history.Change {
	t.Helper()
	select {
	case change, ok := <-changes:
		require.True(t, ok, "the watch ended")
		return change
	case <-time.After(5 * time.Second):
		require.FailNow(t, "no change reported")
		return history.Change{}
	}
}

func noChange(t *testing.T, changes <-chan history.Change) {
	t.Helper()
	select {
	case change := <-changes:
		assert.Fail(t, "unexpected change", "%+v", change)
	case <-time.After(10 * interval):
	}
}

// openFiles counts the descriptors the process holds.
func openFiles(t *testing.T) int {
	t.Helper()
	fds, err := os.ReadDir("/dev/fd")
	require.NoError(t, err)
	return len(fds)
}

func TestWatcherContract(t *testing.T) {
	historytest.WatcherContract(t, func(t *testing.T) (history.Watcher, historytest.Seeder) {
		dir := t.TempDir()
		return newWatcher(dir), newSeeder(dir)
	})
}

func TestWatchKnowsTheConversationsAlreadyThere(t *testing.T) {
	dir := fixtures(t)
	changes, err := newWatcher(dir).Watch(t.Context())
	require.NoError(t, err)
	seeder := newSeeder(dir)
	seeder.convs[gardenID] = seeded{path: filepath.Join(dir, "-work-garden", gardenID+".jsonl"), cwd: "/work/garden"}

	seeder.Append(t, gardenID, historytest.User("And the peppers?"))

	assert.Equal(t, history.Change{
		Kind:           history.ChangeAppended,
		ConversationID: gardenID,
		Path:           filepath.Join(dir, "-work-garden", gardenID+".jsonl"),
	}, nextChange(t, changes))
}

func TestWatchReportsTheGrowthOfASubagent(t *testing.T) {
	dir := fixtures(t)
	changes, err := newWatcher(dir).Watch(t.Context())
	require.NoError(t, err)

	writeFile(t, dir, filepath.Join("-work-shop", shopID, "subagents"), "agent-z9.jsonl", `{"type":"user","uuid":"z"}`+"\n")

	assert.Equal(t, history.Change{
		Kind:           history.ChangeAppended,
		ConversationID: shopID,
		Path:           filepath.Join(dir, "-work-shop", shopID+".jsonl"),
	}, nextChange(t, changes))
}

func TestIsLiveWhileASubagentWrites(t *testing.T) {
	dir := fixtures(t)
	past := time.Now().Add(-time.Hour)
	require.NoError(t, os.Chtimes(filepath.Join(dir, "-work-shop", shopID+".jsonl"), past, past))
	watcher := claudecode.NewWatcherWithOptions(claudecode.Options{Dir: dir, LiveWindow: time.Minute}, zerolog.Nop())

	live, err := watcher.IsLive(t.Context(), history.Conversation{ID: shopID})

	require.NoError(t, err)
	assert.True(t, live, "the file of the sub-agent was just written")
}

func TestIsLiveLooksAtThePathItIsGiven(t *testing.T) {
	dir := fixtures(t)
	path := filepath.Join(dir, "-work-garden", gardenID+".jsonl")
	past := time.Now().Add(-time.Hour)
	require.NoError(t, os.Chtimes(path, past, past))
	watcher := claudecode.NewWatcherWithOptions(claudecode.Options{Dir: dir, LiveWindow: time.Minute}, zerolog.Nop())

	quiet, err := watcher.IsLive(t.Context(), history.Conversation{ID: "ignored", Path: path})
	require.NoError(t, err)
	require.NoError(t, os.Chtimes(path, time.Now(), time.Now()))
	live, err := watcher.IsLive(t.Context(), history.Conversation{ID: "ignored", Path: path})
	require.NoError(t, err)

	assert.False(t, quiet)
	assert.True(t, live)
}

func TestIsLiveRefusesAPathOutsideTheHistory(t *testing.T) {
	dir := fixtures(t)
	watcher := newWatcher(dir)
	outside := filepath.Join(t.TempDir(), "a.jsonl")
	require.NoError(t, os.WriteFile(outside, []byte("{}\n"), 0o600))

	for _, path := range []string{outside, filepath.Join(dir, "..", "a.jsonl"), filepath.Join(dir, "-work-garden", "gone.jsonl")} {
		_, err := watcher.IsLive(t.Context(), history.Conversation{Path: path})

		require.ErrorIs(t, err, history.ErrConversationNotFound, path)
	}
}

func TestWatchWaitsForTheHistoryToAppear(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "projects")
	changes, err := newWatcher(dir).Watch(t.Context())
	require.NoError(t, err)
	noChange(t, changes)

	writeFile(t, dir, "-work-new", "a.jsonl", `{"type":"user","uuid":"u1"}`+"\n")

	change := nextChange(t, changes)
	assert.Equal(t, history.ChangeCreated, change.Kind)
	assert.Equal(t, "a", change.ConversationID)
}

func TestWatchIgnoresWhatIsNoConversation(t *testing.T) {
	dir := fixtures(t)
	changes, err := newWatcher(dir).Watch(t.Context())
	require.NoError(t, err)

	writeFile(t, dir, "-work-shop", "notes.txt", "more notes\n")
	writeFile(t, dir, filepath.Join("-work-shop", "memory"), "MEMORY.md", "- more\n")
	writeFile(t, dir, ".", "stray.jsonl", "{}\n")
	require.NoError(t, os.Mkdir(filepath.Join(dir, "-work-shop", "folder.jsonl"), 0o700))
	require.NoError(t, os.Remove(filepath.Join(dir, "-work-garden", photoID+".jsonl")))

	noChange(t, changes)
}

func TestWatchHoldsAsManyDescriptorsWhateverTheHistory(t *testing.T) {
	dir := t.TempDir()
	changes, err := newWatcher(dir).Watch(t.Context())
	require.NoError(t, err)
	writeFile(t, dir, "-p0", "first.jsonl", "{}\n")
	nextChange(t, changes)
	before := openFiles(t)

	for i := range 400 {
		writeFile(t, dir, fmt.Sprintf("-p%d", i%20), fmt.Sprintf("c%d.jsonl", i), "{}\n")
	}
	for range 400 {
		nextChange(t, changes)
	}
	after := openFiles(t)

	assert.InDelta(t, before, after, 4, "the descriptors do not grow with the number of files")
}

func TestWatchGoesOnWhenTheHistoryCannotBeRead(t *testing.T) {
	dir := t.TempDir()
	changes, err := newWatcher(dir).Watch(t.Context())
	require.NoError(t, err)

	require.NoError(t, os.Chmod(dir, 0o000))
	time.Sleep(5 * interval)
	require.NoError(t, os.Chmod(dir, 0o700))
	writeFile(t, dir, "-w", "a.jsonl", "{}\n")

	assert.Equal(t, "a", nextChange(t, changes).ConversationID)
}

func TestWatchFailsOnAHistoryItCannotRead(t *testing.T) {
	dir := t.TempDir()
	require.NoError(t, os.Chmod(dir, 0o000))
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })

	_, err := newWatcher(dir).Watch(t.Context())

	require.Error(t, err)
}

func TestIsLiveForgetsAConversationLeftAlone(t *testing.T) {
	dir := fixtures(t)
	later := func() time.Time { return time.Now().Add(time.Minute) }
	watcher := claudecode.NewWatcherWithOptions(claudecode.Options{Dir: dir, LiveWindow: time.Second, Now: later}, zerolog.Nop())

	live, err := watcher.IsLive(t.Context(), history.Conversation{ID: shopID})

	require.NoError(t, err)
	assert.False(t, live)
}
