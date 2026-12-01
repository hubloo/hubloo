package claudecode_test

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/claudecode"
	"github.com/hubloo/hubloo/internal/history/historytest"
)

const (
	shopID   = "0b9a6c1e-5d2f-4e7a-9c3b-2f1e0d9c8b7a"
	gardenID = "4c3d2e1f-7a6b-4c5d-8e9f-0a1b2c3d4e5f"
	photoID  = "9e8d7c6b-5a49-4382-9170-6f5e4d3c2b1a"
	emptyID  = "1a2b3c4d-0000-4000-8000-00000000000e"
)

func newSource(dir string) history.Source {
	return claudecode.NewSourceWithOptions(claudecode.Options{Dir: dir}, zerolog.Nop())
}

func listed(t *testing.T, source history.Source) map[string]history.Conversation {
	t.Helper()
	convs, err := source.List(t.Context())
	require.NoError(t, err)
	byID := map[string]history.Conversation{}
	for _, conv := range convs {
		byID[conv.ID] = conv
	}
	return byID
}

func TestSourceContract(t *testing.T) {
	historytest.SourceContract(t, func(t *testing.T) (history.Source, historytest.Seeder) {
		dir := t.TempDir()
		return newSource(dir), newSeeder(dir)
	})
}

func TestListDescribesTheConversations(t *testing.T) {
	dir := fixtures(t)
	written := time.Date(2026, 11, 2, 9, 5, 0, 0, time.UTC)
	for path, at := range map[string]time.Time{
		filepath.Join(dir, "-work-shop", shopID+".jsonl"):                                                           written.Add(-time.Minute),
		filepath.Join(dir, "-work-shop", shopID, "subagents", "agent-a1b2c3.jsonl"):                                 written,
		filepath.Join(dir, "-work-shop", shopID, "subagents", "workflows", "wf_0d1e2f3a-4b5", "agent-w1c2d3.jsonl"): written.Add(-time.Minute),
	} {
		require.NoError(t, os.Chtimes(path, at, at))
	}

	convs, err := newSource(dir).List(t.Context())
	require.NoError(t, err)

	require.Len(t, convs, 4, "the sub-agents, tool results, memory and stray files are no conversations")
	shop := convs[1]
	assert.Equal(t, history.Conversation{
		ID:            shopID,
		Cwd:           "/work/shop",
		Title:         "Shipping fee in the cart total",
		StartedAt:     time.Date(2026, 11, 2, 9, 0, 0, 0, time.UTC),
		UpdatedAt:     time.Date(2026, 11, 2, 9, 1, 1, 0, time.UTC),
		WrittenAt:     written,
		MessageCount:  7,
		ContextTokens: 21,
		Model:         "model-x",
		Path:          filepath.Join(dir, "-work-shop", shopID+".jsonl"),
		Size: fileSize(t, filepath.Join(dir, "-work-shop", shopID+".jsonl")) +
			fileSize(t, filepath.Join(dir, "-work-shop", shopID, "subagents", "agent-a1b2c3.jsonl")) +
			fileSize(t, filepath.Join(dir, "-work-shop", shopID, "subagents", "workflows", "wf_0d1e2f3a-4b5", "agent-w1c2d3.jsonl")),
	}, shop)
	assert.Equal(t, emptyID, convs[0].ID, "a conversation without times is as recent as its file")
	assert.Equal(t, []string{photoID, gardenID}, []string{convs[2].ID, convs[3].ID})
}

func TestAConversationTellsTheContextTheLastCallOfItsAgentLeft(t *testing.T) {
	dir := t.TempDir()
	content, err := os.ReadFile(filepath.Join("testdata", "context.jsonl"))
	require.NoError(t, err)
	writeFile(t, dir, "-work-shop", "5e6f7a8b-1c2d-4e3f-9a0b-c1d2e3f4a5b6.jsonl", string(content))
	writeFile(t, dir, "-work-shop", "fresh.jsonl", `{"type":"user","message":{"role":"user","content":"Hi"},"uuid":"u1"}
`)

	conv, err := newSource(dir).Get(t.Context(), "5e6f7a8b-1c2d-4e3f-9a0b-c1d2e3f4a5b6")
	require.NoError(t, err)
	fresh, err := newSource(dir).Get(t.Context(), "fresh")
	require.NoError(t, err)

	assert.Equal(t, int64(5+800+32000+195), conv.ContextTokens,
		"the last call of the agent, read from the cache or not, and written; neither a sub-agent nor a synthetic message")
	assert.Equal(t, "claude-opus-4-5-20251101", conv.Model)
	assert.Zero(t, fresh.ContextTokens, "no call yet")
	assert.Empty(t, fresh.Model)
}

func TestAConversationStartsWithItsFirstMessage(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "-w", "a.jsonl", `{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-01T08:00:00Z"}
{"type":"user","message":{"role":"user","content":"Fix it"},"uuid":"u1","timestamp":"2026-11-02T09:00:00Z"}
{"type":"assistant","message":{"role":"assistant","content":"Done"},"uuid":"u2","timestamp":"2026-11-02T09:01:00Z"}
`)
	writeFile(t, dir, "-w", "b.jsonl", `{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-01T08:00:00Z"}
`)

	byID := listed(t, newSource(dir))

	assert.Equal(t, time.Date(2026, 11, 2, 9, 0, 0, 0, time.UTC), byID["a"].StartedAt)
	assert.Equal(t, time.Date(2026, 11, 2, 9, 1, 0, 0, time.UTC), byID["a"].UpdatedAt)
	assert.Equal(t, time.Date(2026, 11, 1, 8, 0, 0, 0, time.UTC), byID["b"].StartedAt, "without a message, the first time there is")
}

func TestListTitles(t *testing.T) {
	byID := listed(t, newSource(fixtures(t)))

	assert.Equal(t, "Watering schedule for the garden", byID[gardenID].Title, "the summary of older versions")
	photo := byID[photoID].Title
	assert.True(t, strings.HasPrefix(photo, "Here is a photo of the north bed of the garden"), photo)
	assert.True(t, strings.HasSuffix(photo, "…"), photo)
	assert.LessOrEqual(t, utf8.RuneCountInString(photo), 81)
	assert.Empty(t, byID[emptyID].Title)
	assert.Zero(t, byID[emptyID].MessageCount)
	assert.Empty(t, byID[emptyID].Cwd)
}

func TestListPrefersTheGeneratedTitleToThePrompt(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "-w", "a.jsonl", `{"type":"user","message":{"role":"user","content":"Fix it"},"uuid":"u1","timestamp":"2026-11-02T09:00:00Z"}
{"type":"ai-title","aiTitle":"Fix the build"}
`)
	writeFile(t, dir, "-w", "b.jsonl", `{"type":"user","message":"not an object","uuid":"u1"}
{"type":"user","message":{"role":"user","content":42},"uuid":"u2"}
{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued"},"uuid":"u3"}
{"type":"user","isSidechain":true,"message":{"role":"user","content":"From a sub-agent"},"uuid":"u4"}
{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"ok"},{"type":"text","text":"  Then   the   docs "}]},"uuid":"u5"}
`)

	byID := listed(t, newSource(dir))

	assert.Equal(t, "Fix the build", byID["a"].Title)
	assert.Equal(t, "Then the docs", byID["b"].Title)
}

func TestListCutsAPromptWithoutSpaces(t *testing.T) {
	dir := t.TempDir()
	long := strings.Repeat("é", 120)
	writeFile(t, dir, "-w", "a.jsonl", `{"type":"user","message":{"role":"user","content":"`+long+`"},"uuid":"u1"}`+"\n")

	title := listed(t, newSource(dir))["a"].Title

	assert.Equal(t, strings.Repeat("é", 80)+"…", title)
}

func TestListNeverCutsACharacterOfThePromptInHalf(t *testing.T) {
	dir := t.TempDir()
	family := "\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466"
	writeFile(t, dir, "-w", "a.jsonl", `{"type":"user","message":{"role":"user","content":"`+strings.Repeat(family, 100)+`"},"uuid":"u1"}`+"\n")

	title := listed(t, newSource(dir))["a"].Title

	assert.Equal(t, strings.Repeat(family, 80)+"…", title)
}

func TestListFollowsTheFiles(t *testing.T) {
	dir := fixtures(t)
	source := newSource(dir)
	require.Len(t, listed(t, source), 4)
	require.Len(t, listed(t, source), 4, "an unchanged file is listed from memory")

	path := filepath.Join(dir, "-work-garden", gardenID+".jsonl")
	file, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
	require.NoError(t, err)
	_, err = file.WriteString(`{"type":"custom-title","customTitle":"Tomatoes"}` + "\n")
	require.NoError(t, err)
	require.NoError(t, file.Close())
	require.NoError(t, os.Remove(filepath.Join(dir, "-work-garden", photoID+".jsonl")))
	require.NoError(t, os.Mkdir(filepath.Join(dir, "-work-garden", "folder.jsonl"), 0o700))

	byID := listed(t, source)

	assert.Len(t, byID, 3)
	assert.Equal(t, "Tomatoes", byID[gardenID].Title)
}

func TestListWithoutAHistory(t *testing.T) {
	convs, err := newSource(filepath.Join(t.TempDir(), "none")).List(t.Context())

	require.NoError(t, err)
	assert.Empty(t, convs)
}

func TestListKeepsAnUnreadableFileForTheImportToCount(t *testing.T) {
	dir := fixtures(t)
	path := writeFile(t, dir, "-w", "a.jsonl", "{}\n")
	require.NoError(t, os.Chmod(path, 0o000))
	t.Cleanup(func() { _ = os.Chmod(path, 0o600) })
	source := newSource(dir)

	byID := listed(t, source)
	sink := historytest.NewRecordingSink()
	job := history.NewMemoryImporter(source, sink, zerolog.Nop()).Start(t.Context(), "usr_1")
	<-job.Done()

	assert.Len(t, byID, 5)
	assert.Equal(t, path, byID["a"].Path)
	assert.Empty(t, byID["a"].Title)
	require.NoError(t, job.Err())
	assert.True(t, byID["a"].Unreadable)
	assert.Equal(t, history.Progress{Total: 5, Done: 5, Imported: 3, Failed: 1, Skipped: 1}, job.Progress(),
		"the conversation without any message is skipped")
}

func TestReadKeepsTheEntriesOfTheConversation(t *testing.T) {
	dir := fixtures(t)
	path := filepath.Join(dir, "-work-shop", shopID+".jsonl")

	transcript, err := read(t.Context(), newSource(dir), shopID, 0)
	require.NoError(t, err)

	assert.Equal(t, []history.Role{
		history.RoleUser, history.RoleUser, history.RoleUser, history.RoleSystem, history.RoleAssistant,
		history.RoleAssistant, history.RoleUser, history.RoleAssistant, history.RoleSystem, history.RoleUser,
		history.RoleAssistant,
	}, roles(transcript.Entries))
	workflow := transcript.Entries[10]
	assert.True(t, workflow.Subagent)
	assert.Equal(t, "w1c2d3", workflow.AgentID, "the sub-agents of a workflow are read too")
	subagent := transcript.Entries[9]
	assert.True(t, subagent.Subagent)
	assert.Equal(t, "a1b2c3", subagent.AgentID)
	assert.Equal(t, "toolu_02", subagent.ToolUseID, "the meta file names the call that started the sub-agent")
	assert.Empty(t, workflow.ToolUseID, "a meta file that names no call")
	assert.Equal(t, "b0000000-0000-4000-8000-000000000001", subagent.UUID)
	assert.Equal(t, 2, transcript.Malformed)
	assert.Equal(t, 8, transcript.Skipped)
	assert.Equal(t, fileSize(t, path), transcript.Offset)
	data, err := os.ReadFile(path)
	require.NoError(t, err)
	assert.Equal(t, strings.Split(string(data), "\n")[1], string(transcript.Entries[0].Raw))
	second := transcript.Entries[1]
	assert.Equal(t, "a0000000-0000-4000-8000-000000000002", second.UUID)
	assert.Equal(t, "a0000000-0000-4000-8000-000000000001", second.ParentUUID)
	assert.Equal(t, time.Date(2026, 11, 2, 9, 0, 1, 0, time.UTC), second.Timestamp)
	assert.Empty(t, transcript.Entries[0].ParentUUID)
}

func TestReadMarksTheEntriesOfSubagents(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "-w", "a.jsonl", `{"type":"user","isSidechain":true,"uuid":"u1","timestamp":"not a time"}`+"\n")

	transcript, err := read(t.Context(), newSource(dir), "a", 0)

	require.NoError(t, err)
	require.Len(t, transcript.Entries, 1)
	assert.True(t, transcript.Entries[0].Subagent)
	assert.True(t, transcript.Entries[0].Timestamp.IsZero())
}

func TestReadLeavesALineBeingWritten(t *testing.T) {
	dir := t.TempDir()
	first := `{"type":"user","uuid":"u1"}` + "\r\n"
	path := writeFile(t, dir, "-w", "a.jsonl", first+`{"type":"assistant","uu`)
	source := newSource(dir)

	transcript, err := read(t.Context(), source, "a", 0)
	require.NoError(t, err)
	require.Len(t, transcript.Entries, 1)
	assert.JSONEq(t, `{"type":"user","uuid":"u1"}`, string(transcript.Entries[0].Raw))
	assert.NotContains(t, string(transcript.Entries[0].Raw), "\r")
	assert.Equal(t, int64(len(first)), transcript.Offset)

	require.NoError(t, os.WriteFile(path, []byte(first+`{"type":"assistant","uuid":"u2"}`+"\n"), 0o600))
	next, err := read(t.Context(), source, "a", transcript.Offset)
	require.NoError(t, err)

	require.Len(t, next.Entries, 1)
	assert.Equal(t, "u2", next.Entries[0].UUID)
	assert.Equal(t, fileSize(t, path), next.Offset)
}

func TestReadSkipsTheLinesTooLong(t *testing.T) {
	dir := t.TempDir()
	huge := `{"type":"user","uuid":"big","message":{"role":"user","content":"` + strings.Repeat("x", 300<<10) + `"}}`
	writeFile(t, dir, "-w", "a.jsonl", huge+"\n"+`{"type":"assistant","uuid":"u2"}`+"\n")

	bounded, err := read(t.Context(), claudecode.NewSourceWithOptions(claudecode.Options{Dir: dir, MaxLineSize: 100 << 10}, zerolog.Nop()), "a", 0)
	require.NoError(t, err)
	whole, err := read(t.Context(), newSource(dir), "a", 0)
	require.NoError(t, err)

	assert.Equal(t, 1, bounded.Malformed)
	require.Len(t, bounded.Entries, 1)
	assert.Equal(t, "u2", bounded.Entries[0].UUID)
	assert.Equal(t, whole.Offset, bounded.Offset)
	require.Len(t, whole.Entries, 2)
	assert.Len(t, whole.Entries[0].Raw, len(huge))
}

func TestReadStopsWhenCancelled(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "-w", "a.jsonl", strings.Repeat(`{"type":"user","uuid":"u"}`+"\n", 1000))
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	_, err := read(ctx, newSource(dir), "a", 0)

	require.ErrorIs(t, err, context.Canceled)
}

func TestReadFindsTheLatestOfTwinConversations(t *testing.T) {
	dir := t.TempDir()
	older := writeFile(t, dir, "-old", "a.jsonl", `{"type":"user","uuid":"old"}`+"\n")
	writeFile(t, dir, "-new", "a.jsonl", `{"type":"user","uuid":"new"}`+"\n")
	require.NoError(t, os.Mkdir(filepath.Join(dir, "-dir"), 0o700))
	require.NoError(t, os.Mkdir(filepath.Join(dir, "-dir", "a.jsonl"), 0o700))
	past := time.Now().Add(-time.Hour)
	require.NoError(t, os.Chtimes(older, past, past))

	transcript, err := read(t.Context(), newSource(dir), "a", 0)

	require.NoError(t, err)
	assert.Equal(t, "new", transcript.Entries[0].UUID)
}

func TestReadUsesThePathTheConversationWasListedWith(t *testing.T) {
	dir := t.TempDir()
	older := writeFile(t, dir, "-old", "a.jsonl", `{"type":"user","uuid":"old"}`+"\n")
	writeFile(t, dir, "-new", "a.jsonl", `{"type":"user","uuid":"new"}`+"\n")
	past := time.Now().Add(-time.Hour)
	require.NoError(t, os.Chtimes(older, past, past))
	outside := writeFile(t, t.TempDir(), "-w", "a.jsonl", `{"type":"user","uuid":"outside"}`+"\n")
	source := newSource(dir)

	uuidOf := func(conv history.Conversation) string {
		var uuid string
		_, err := source.Read(t.Context(), conv, nil, func(batch history.Batch) error {
			uuid = batch.Entries[0].UUID
			return nil
		})
		require.NoError(t, err)
		return uuid
	}

	assert.Equal(t, "old", uuidOf(history.Conversation{ID: "a", Path: older}))
	assert.Equal(t, "new", uuidOf(history.Conversation{ID: "a", Path: outside}), "a path outside the history is not read")
	assert.Equal(t, "new", uuidOf(history.Conversation{ID: "a", Path: filepath.Join(dir, "-gone", "a.jsonl")}))
}

func TestImportKeepsTheLatestOfTwinConversations(t *testing.T) {
	dir := t.TempDir()
	older := writeFile(t, dir, "-old", "a.jsonl", `{"type":"user","uuid":"old"}`+"\n")
	newer := writeFile(t, dir, "-new", "a.jsonl", `{"type":"user","uuid":"new"}`+"\n"+`{"type":"assistant","uuid":"new2"}`+"\n")
	past := time.Now().Add(-time.Hour)
	require.NoError(t, os.Chtimes(older, past, past))
	source := newSource(dir)
	sink := historytest.NewRecordingSink()
	importer := history.NewMemoryImporter(source, sink, zerolog.Nop())

	convs, err := source.List(t.Context())
	require.NoError(t, err)
	first := importer.Start(t.Context(), "usr_1")
	<-first.Done()
	again := importer.Start(t.Context(), "usr_1")
	<-again.Done()

	require.Len(t, convs, 1)
	assert.Equal(t, newer, convs[0].Path)
	assert.Equal(t, []string{"new", "new2"}, sink.Stored("usr_1", "a"))
	assert.Equal(t, history.Progress{Total: 1, Done: 1}, again.Progress(), "nothing is imported again")
}

func TestImportSkipsTheConversationsWithoutMessagesUntilTheyHaveOne(t *testing.T) {
	dir := t.TempDir()
	queued := writeFile(t, dir, "-w", "queued.jsonl",
		`{"type":"queue-operation","operation":"enqueue","timestamp":"2026-11-02T09:00:00Z","sessionId":"queued"}`+"\n"+
			`{"type":"queue-operation","operation":"dequeue","timestamp":"2026-11-02T09:00:01Z","sessionId":"queued"}`+"\n")
	writeFile(t, dir, "-w", "summary.jsonl", `{"type":"summary","summary":"Old work","leafUuid":"x"}`+"\n")
	writeFile(t, dir, "-w", "garbage.jsonl", "not json\n\x00\x01\n{\"half\":\n")
	writeFile(t, dir, "-w", "talk.jsonl", `{"type":"user","uuid":"u1","message":{"role":"user","content":"Hi"}}`+"\n")
	source := newSource(dir)
	sink := historytest.NewRecordingSink()
	importer := history.NewMemoryImporter(source, sink, zerolog.Nop())

	job := importer.Start(t.Context(), "usr_1")
	<-job.Done()

	require.NoError(t, job.Err())
	assert.Equal(t, history.Progress{Total: 4, Done: 4, Imported: 1, Skipped: 3}, job.Progress())
	assert.Equal(t, []string{"talk"}, sink.Imports())
	require.ErrorIs(t, importer.Import(t.Context(), "usr_1", "queued"), history.ErrConversationEmpty)

	file, err := os.OpenFile(queued, os.O_APPEND|os.O_WRONLY, 0)
	require.NoError(t, err)
	_, err = file.WriteString(`{"type":"user","uuid":"u2","timestamp":"2026-11-02T09:00:02Z","message":{"role":"user","content":"Go"}}` + "\n")
	require.NoError(t, err)
	require.NoError(t, file.Close())
	require.NoError(t, importer.Import(t.Context(), "usr_1", "queued"))

	assert.Equal(t, []string{"u2"}, sink.Stored("usr_1", "queued"))
}

func TestReadFailsOnABadOffset(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "-w", "a.jsonl", "{}\n")

	_, err := read(t.Context(), newSource(dir), "a", -1)

	require.ErrorContains(t, err, "seek")
}

func TestReadFailsOnAFolderItCannotRead(t *testing.T) {
	dir := t.TempDir()
	path := writeFile(t, dir, "-w", "a.jsonl", "{}\n")
	require.NoError(t, os.Chmod(path, 0o000))
	t.Cleanup(func() { _ = os.Chmod(path, 0o600) })

	_, err := read(t.Context(), newSource(dir), "a", 0)

	require.ErrorContains(t, err, "open")
}

func TestModuleProvidesTheSourceAndTheWatcher(t *testing.T) {
	var source history.Source
	var watcher history.Watcher
	app := fx.New(
		fx.NopLogger,
		fx.Supply(config.Config{ClaudeProjectsDir: fixtures(t)}, zerolog.Nop()),
		claudecode.Module,
		fx.Populate(&source, &watcher),
	)
	require.NoError(t, app.Err())

	convs, err := source.List(t.Context())
	require.NoError(t, err)
	live, err := watcher.IsLive(t.Context(), history.Conversation{ID: shopID})
	require.NoError(t, err)

	assert.Len(t, convs, 4)
	assert.True(t, live, "the fixtures were just copied")
}

func TestListInAFolderWhoseNameLooksLikeAPattern(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "odd[1]*?")
	writeFile(t, dir, "-w", "a.jsonl", `{"type":"user","uuid":"u1"}`+"\n")

	byID := listed(t, newSource(dir))
	transcript, err := read(t.Context(), newSource(dir), "a", 0)

	require.NoError(t, err)
	assert.Contains(t, byID, "a")
	assert.Len(t, transcript.Entries, 1)
}

func TestReadRefusesACursorOnAVanishedSubagent(t *testing.T) {
	dir := fixtures(t)
	source := newSource(dir)
	_, result, err := historytest.ReadAll(t.Context(), source, shopID, nil)
	require.NoError(t, err)
	require.Contains(t, result.Cursor, "agent-a1b2c3")

	require.NoError(t, os.RemoveAll(filepath.Join(dir, "-work-shop", shopID, "subagents")))
	_, _, err = historytest.ReadAll(t.Context(), source, shopID, result.Cursor)

	require.ErrorIs(t, err, history.ErrConversationRewritten)
}

func TestReadHandsBoundedBatches(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, dir, "-w", "a.jsonl", strings.Repeat(`{"type":"user","uuid":"u"}`+"\n", 600))
	source := newSource(dir)

	var batches []history.Batch
	result, err := source.Read(t.Context(), history.Conversation{ID: "a"}, nil, func(batch history.Batch) error {
		batches = append(batches, batch)
		return nil
	})
	require.NoError(t, err)
	rest, err := read(t.Context(), source, "a", batches[1].Cursor[""])
	require.NoError(t, err)

	require.Len(t, batches, 3)
	assert.Len(t, batches[0].Entries, 256)
	assert.Less(t, batches[0].Cursor[""], batches[1].Cursor[""])
	assert.Equal(t, result.Cursor, batches[2].Cursor)
	assert.Len(t, rest.Entries, 600-512)
}

func TestReadHoldsALargeConversationInBoundedMemory(t *testing.T) {
	if testing.Short() {
		t.Skip("writes a large file")
	}
	dir := t.TempDir()
	line := `{"type":"assistant","uuid":"u","message":{"role":"assistant","content":"` + strings.Repeat("x", 16<<10) + `"}}` + "\n"
	path := filepath.Join(dir, "-w", "a.jsonl")
	require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o700))
	file, err := os.Create(path)
	require.NoError(t, err)
	for range 4096 {
		_, err := file.WriteString(line)
		require.NoError(t, err)
	}
	require.NoError(t, file.Close())
	runtime.GC()
	var stats runtime.MemStats
	runtime.ReadMemStats(&stats)
	base, peak := stats.HeapAlloc, stats.HeapAlloc

	count := 0
	_, err = newSource(dir).Read(t.Context(), history.Conversation{ID: "a"}, nil, func(batch history.Batch) error {
		count += len(batch.Entries)
		runtime.ReadMemStats(&stats)
		peak = max(peak, stats.HeapAlloc)
		return nil
	})

	require.NoError(t, err)
	assert.Equal(t, 4096, count)
	assert.Less(t, peak-base, uint64(fileSize(t, path)/3), "a read holds a few batches, not the conversation")
}

func TestImportFollowsARenameWithoutTime(t *testing.T) {
	dir := t.TempDir()
	path := writeFile(t, dir, "-w", "a.jsonl", `{"type":"user","uuid":"u1","timestamp":"2026-11-02T09:00:00Z","message":{"role":"user","content":"Fix it"}}`+"\n")
	source := newSource(dir)
	sink := historytest.NewRecordingSink()
	importer := history.NewMemoryImporter(source, sink, zerolog.Nop())
	require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

	file, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o600)
	require.NoError(t, err)
	_, err = file.WriteString(`{"type":"custom-title","customTitle":"Fixed","sessionId":"a"}` + "\n")
	require.NoError(t, err)
	require.NoError(t, file.Close())
	require.NoError(t, importer.Import(t.Context(), "usr_1", "a"))

	calls := sink.Calls()
	last := calls[len(calls)-1]
	assert.Equal(t, "Fixed", last.Conversation.Title)
	assert.Equal(t, fileSize(t, path), last.Conversation.Size)
	assert.Equal(t, history.Cursor{"": fileSize(t, path)}, last.Cursor)
	assert.Empty(t, last.Entries)
	assert.Equal(t, []string{"u1"}, sink.Stored("usr_1", "a"))
}

func TestListReadsOnlyWhatWasAppended(t *testing.T) {
	dir := t.TempDir()
	first := `{"type":"user","uuid":"u1","message":{"role":"user","content":"First"}}` + "\n"
	path := writeFile(t, dir, "-w", "a.jsonl", first)
	source := newSource(dir)
	require.Equal(t, 1, listed(t, source)["a"].MessageCount)

	garbage := strings.Repeat("#", len(first)-1) + "\n"
	rewritten := garbage + `{"type":"assistant","uuid":"u2"}` + "\n" + `{"type":"custom-title","customTitle":"Named"}` + "\n"
	require.NoError(t, os.WriteFile(path, []byte(rewritten), 0o600))
	conv := listed(t, source)["a"]

	assert.Equal(t, 2, conv.MessageCount, "the summary went on from where it stopped")
	assert.Equal(t, "Named", conv.Title)
}

func roles(entries []history.Entry) []history.Role {
	out := make([]history.Role, 0, len(entries))
	for _, entry := range entries {
		out = append(out, entry.Role)
	}
	return out
}
