// Package claudecode reads the history the claudecode executor keeps on the machine: under its
// projects folder, one folder per working directory (the path with its separators and dots
// replaced by dashes), holding one JSON Lines file per conversation, named after the session.
package claudecode

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	executor "github.com/hubloo/hubloo/internal/executor/claudecode"
	"github.com/hubloo/hubloo/internal/history"
)

// Module provides the history of the configured projects folder as the Source and the Watcher,
// and the translation of its entries into items.
var Module = fx.Module("history/claudecode", fx.Provide(NewSource, NewWatcher, executor.NewHistoryTranslator))

// extension is the extension of a conversation file.
const extension = ".jsonl"

// Defaults of the Options.
const (
	// DefaultMaxLineSize bounds a line: a single entry holding a large tool result reaches several
	// megabytes.
	DefaultMaxLineSize = 64 << 20
	// DefaultInterval is how often the watcher looks at the history while a conversation is being
	// written, and DefaultIdleInterval while none is.
	DefaultInterval     = 2 * time.Second
	DefaultIdleInterval = 5 * time.Second
	DefaultLiveWindow   = 10 * time.Second
	// DefaultRecentWindow keeps a conversation left alone for a few hours, the user away, among
	// those whose files every look stats: a few hundred files at most on a busy day.
	DefaultRecentWindow = 6 * time.Hour
	// DefaultSweepInterval bounds how long a conversation older than the recent window, resumed,
	// grows unseen; a sweep costs a stat of every file, tens of milliseconds on a long history.
	DefaultSweepInterval = time.Minute
)

// Options tune the source and the watcher; a zero field takes its default.
type Options struct {
	// Dir is the projects folder.
	Dir string
	// MaxLineSize is the longest line read; longer lines are skipped and counted as malformed.
	MaxLineSize int
	// Interval is how often the watcher looks for changes while a conversation is being written:
	// one was within the live window, or the last look found something.
	Interval time.Duration
	// IdleInterval is how often the watcher looks for changes otherwise; never below Interval.
	IdleInterval time.Duration
	// RecentWindow is how recently a conversation must have been written for every look to stat
	// its files; the others are looked at again only when their folder changes, or by a sweep.
	RecentWindow time.Duration
	// SweepInterval is how often the watcher stats every file of the history again.
	SweepInterval time.Duration
	// LiveWindow is how recently a conversation must have been written to be live.
	LiveWindow time.Duration
	// Now is the clock, time.Now by default.
	Now func() time.Time
}

func (o Options) withDefaults() Options {
	if o.MaxLineSize <= 0 {
		o.MaxLineSize = DefaultMaxLineSize
	}
	if o.Interval <= 0 {
		o.Interval = DefaultInterval
	}
	if o.IdleInterval <= 0 {
		o.IdleInterval = DefaultIdleInterval
	}
	o.IdleInterval = max(o.IdleInterval, o.Interval)
	if o.RecentWindow <= 0 {
		o.RecentWindow = DefaultRecentWindow
	}
	if o.SweepInterval <= 0 {
		o.SweepInterval = DefaultSweepInterval
	}
	if o.LiveWindow <= 0 {
		o.LiveWindow = DefaultLiveWindow
	}
	if o.Now == nil {
		o.Now = time.Now
	}
	return o
}

// The batches a read hands over are bounded in entries and in bytes, so that reading a long
// conversation holds a few megabytes at most.
const (
	maxBatchEntries = 256
	maxBatchBytes   = 4 << 20
)

// mainFile is the key of the main file of a conversation in its cursors.
const mainFile = ""

// summary is what reading a conversation file gathered up to offset, with the state of the file
// then: an unchanged file is not read again, a file that only grew is read on from offset.
type summary struct {
	state        fileState
	offset       int64
	conv         history.Conversation
	customTitle  string
	aiTitle      string
	summaryTitle string
	prompt       string
	// firstAt is the time of the first line that has one, which starts a conversation without
	// any message yet.
	firstAt time.Time
}

// add gathers a line. The conversation starts with its first message: the executor may write
// bookkeeping before it, such as the queue of the prompts, long before the user sends one.
func (s *summary) add(rec record) {
	if at, ok := rec.time(); ok {
		if s.firstAt.IsZero() {
			s.firstAt = at
		}
		if s.conv.StartedAt.IsZero() && (rec.Type == "user" || rec.Type == "assistant") {
			s.conv.StartedAt = at
		}
		s.conv.UpdatedAt = at
	}
	if s.conv.Cwd == "" {
		s.conv.Cwd = rec.Cwd
	}
	switch rec.Type {
	case "user", "assistant":
		s.conv.MessageCount++
	case "custom-title":
		s.customTitle = rec.CustomTitle
	case "ai-title":
		s.aiTitle = rec.AITitle
	case "summary":
		s.summaryTitle = rec.Summary
	}
	if s.prompt == "" {
		s.prompt = rec.prompt()
	}
	if tokens, model, ok := rec.context(); ok {
		s.conv.ContextTokens, s.conv.Model = tokens, model
	}
}

// conversation is the description of the summarised conversation; one without any time is as
// recent as its file.
func (s summary) conversation() history.Conversation {
	conv := s.conv
	conv.Title = firstOf(s.customTitle, s.aiTitle, s.summaryTitle, cut(s.prompt))
	if conv.StartedAt.IsZero() {
		conv.StartedAt = s.firstAt
	}
	if conv.UpdatedAt.IsZero() {
		conv.UpdatedAt = s.state.modTime.UTC()
		conv.StartedAt = conv.UpdatedAt
	}
	return conv
}

type files struct {
	opts Options
	log  zerolog.Logger

	mu    sync.Mutex
	cache map[string]summary
}

// NewSource returns the Source of the configured projects folder.
func NewSource(cfg config.Config, log zerolog.Logger) history.Source {
	return NewSourceWithOptions(Options{Dir: cfg.ClaudeProjectsDir}, log)
}

// NewSourceWithOptions returns the Source of opts.Dir.
func NewSourceWithOptions(opts Options, log zerolog.Logger) history.Source {
	return &files{opts: opts.withDefaults(), log: log, cache: map[string]summary{}}
}

// List describes the conversation files directly inside each project folder; the folders of a
// session beside its file (sub-agents, tool results) and the other files are not conversations.
func (f *files) List(ctx context.Context) ([]history.Conversation, error) {
	states, err := scanTree(f.opts.Dir)
	if err != nil {
		return nil, fmt.Errorf("list the conversations: %w", err)
	}
	paths := latestOfTwins(states)
	convs := make([]history.Conversation, 0, len(paths))
	for _, path := range paths {
		if err := ctx.Err(); err != nil {
			return nil, fmt.Errorf("list the conversations: %w", err)
		}
		conv, err := f.describe(ctx, path, states[path])
		switch {
		case errors.Is(err, fs.ErrNotExist):
			continue
		case ctx.Err() != nil:
			return nil, fmt.Errorf("list the conversations: %w", ctx.Err())
		case err != nil:
			// One unreadable file must not hide the others: it is listed bare, and the import
			// that fails to read it counts it.
			f.log.Warn().Err(err).Str("conversation", conversationID(path)).Msg("describe a conversation")
			modTime := states[path].main.modTime.UTC()
			conv = history.Conversation{
				ID: conversationID(path), Path: path, StartedAt: modTime, UpdatedAt: modTime, Size: states[path].size(),
				WrittenAt: states[path].writtenAt(), Unreadable: true,
			}
		}
		convs = append(convs, conv)
	}
	f.forget(states)
	sort.SliceStable(convs, func(i, j int) bool { return convs[i].UpdatedAt.After(convs[j].UpdatedAt) })
	return convs, nil
}

// latestOfTwins returns the paths of the conversations, in order, keeping for an identifier held
// by several project folders only the most recently written file, the one locate finds: the
// import is keyed by the identifier, and two files under one key would mix their entries.
func latestOfTwins(states map[string]convFiles) []string {
	kept := map[string]string{}
	for _, path := range slices.Sorted(maps.Keys(states)) {
		id := conversationID(path)
		if previous, ok := kept[id]; !ok || states[path].main.modTime.After(states[previous].main.modTime) {
			kept[id] = path
		}
	}
	return slices.Sorted(maps.Values(kept))
}

func (f *files) Get(ctx context.Context, id string) (history.Conversation, error) {
	path, err := locate(f.opts.Dir, id)
	if err != nil {
		return history.Conversation{}, err
	}
	conv, err := statConversation(path)
	if err != nil {
		return history.Conversation{}, err
	}
	return f.describe(ctx, path, conv)
}

// describe describes the conversation whose files are in the given state.
func (f *files) describe(ctx context.Context, path string, files convFiles) (history.Conversation, error) {
	conv, err := f.summarise(ctx, path, files.main)
	conv.Size = files.size()
	conv.WrittenAt = files.writtenAt()
	return conv, err
}

// summarise summarises the main file of a conversation at path, in the given state, from its
// summary when it did not change and from where its summary stopped when it only grew.
func (f *files) summarise(ctx context.Context, path string, state fileState) (history.Conversation, error) {
	f.mu.Lock()
	cached, ok := f.cache[path]
	f.mu.Unlock()
	if ok && !cached.state.differs(state) {
		return cached.conversation(), nil
	}
	sum := summary{conv: history.Conversation{ID: conversationID(path), Path: path}}
	if ok && state.size > cached.state.size {
		sum = cached
	}
	counts, err := f.scan(ctx, path, sum.offset, func(rec record, _ []byte, _ int64) error {
		sum.add(rec)
		return nil
	})
	if err != nil {
		return history.Conversation{}, err
	}
	if counts.total() > 0 {
		f.log.Debug().Str("conversation", sum.conv.ID).Int("malformed", counts.total()).Msg("skipped malformed lines")
	}
	sum.offset, sum.state = counts.end, state
	f.mu.Lock()
	f.cache[path] = sum
	f.mu.Unlock()
	return sum.conversation(), nil
}

// forget drops the summaries of the files that disappeared.
func (f *files) forget(present map[string]convFiles) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for path := range f.cache {
		if _, ok := present[path]; !ok {
			delete(f.cache, path)
		}
	}
}

// Read reads the main file of the conversation, then the file of each of its sub-agents. Each
// batch comes from one file, with the cursor of every file read so far.
func (f *files) Read(ctx context.Context, desc history.Conversation, from history.Cursor, handle func(history.Batch) error) (history.ReadResult, error) {
	path, err := resolve(f.opts.Dir, desc)
	if err != nil {
		return history.ReadResult{}, err
	}
	conv, err := statConversation(path)
	if err != nil {
		return history.ReadResult{}, err
	}
	if err := checkCursor(path, conv, from); err != nil {
		return history.ReadResult{}, err
	}
	result := history.ReadResult{Cursor: maps.Clone(from)}
	if result.Cursor == nil {
		result.Cursor = history.Cursor{}
	}
	if err := f.readFile(ctx, path, mainFile, &result, handle); err != nil {
		return history.ReadResult{}, err
	}
	for _, key := range conv.agentKeys() {
		if err := f.readFile(ctx, conv.paths[key], key, &result, handle); err != nil {
			return history.ReadResult{}, err
		}
	}
	return result, nil
}

// readFile reads one file of a conversation from the cursor of result, under key, and moves the
// cursor on. The entries of a sub-agent's file are marked with its identifier, and with the tool
// call that started it when its meta file names one.
func (f *files) readFile(ctx context.Context, path, key string, result *history.ReadResult, handle func(history.Batch) error) error {
	toolUseID := ""
	if key != mainFile {
		toolUseID = agentToolUseID(path)
	}
	var entries []history.Entry
	size := 0
	flush := func(end int64) error {
		if len(entries) == 0 {
			return nil
		}
		result.Cursor[key] = end
		batch := history.Batch{Entries: entries, Cursor: maps.Clone(result.Cursor)}
		entries, size = nil, 0
		return handle(batch)
	}
	counts, err := f.scan(ctx, path, result.Cursor[key], func(rec record, line []byte, end int64) error {
		entry, ok := rec.entry(line)
		if !ok {
			result.Skipped++
			return nil
		}
		if key != mainFile {
			entry.Subagent, entry.AgentID, entry.ToolUseID = true, agentID(key), toolUseID
		}
		entries = append(entries, entry)
		size += len(line)
		if len(entries) >= maxBatchEntries || size >= maxBatchBytes {
			return flush(end)
		}
		return nil
	})
	if err != nil {
		return err
	}
	if err := flush(counts.end); err != nil {
		return err
	}
	result.Malformed += counts.total()
	result.Cursor[key] = counts.end
	return nil
}

// agentMeta is the part of the meta file of a sub-agent the history reads.
type agentMeta struct {
	ToolUseID string `json:"toolUseId"`
}

// agentToolUseID reads the tool call that started a sub-agent from the meta file beside its file;
// none when the meta file is missing, unreadable or does not say.
func agentToolUseID(path string) string {
	data, err := os.ReadFile(strings.TrimSuffix(path, extension) + ".meta.json")
	if err != nil {
		return ""
	}
	var meta agentMeta
	if json.Unmarshal(data, &meta) != nil {
		return ""
	}
	return meta.ToolUseID
}

// checkCursor refuses a cursor past the end of a file of the conversation, or naming a file that
// is gone: the conversation was rewritten.
func checkCursor(path string, conv convFiles, from history.Cursor) error {
	for key, offset := range from {
		state, ok := conv.main, true
		if key != mainFile {
			state, ok = conv.agents[key]
		}
		if !ok || offset > state.size {
			return fmt.Errorf("read %s from %d in %q: %w", path, offset, key, history.ErrConversationRewritten)
		}
	}
	return nil
}

// scanned is what a scan went through besides the records it handed over.
type scanned struct {
	broken  int
	tooLong int
	end     int64
}

func (s scanned) total() int { return s.broken + s.tooLong }

// scan hands every well-formed line of the file at path from offset to handle, with its record
// and the offset right after it, and stops at the first error of handle. The line is only valid
// during the call.
func (f *files) scan(ctx context.Context, path string, offset int64, handle func(rec record, line []byte, end int64) error) (scanned, error) {
	file, err := os.Open(path) //nolint:gosec // the path is a conversation file of the projects folder
	if err != nil {
		return scanned{}, fmt.Errorf("open %s: %w", path, err)
	}
	defer func() { _ = file.Close() }()
	if _, err := file.Seek(offset, io.SeekStart); err != nil {
		return scanned{}, fmt.Errorf("seek in %s: %w", path, err)
	}
	reader := newLineReader(file, offset, f.opts.MaxLineSize)
	var counts scanned
	for {
		line, err := reader.next(ctx)
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return scanned{}, err
		}
		if len(line) == 0 {
			continue
		}
		rec, ok := parseRecord(line)
		if !ok {
			counts.broken++
			continue
		}
		if err := handle(rec, line, reader.offset); err != nil {
			return scanned{}, err
		}
	}
	counts.tooLong = reader.tooLong
	counts.end = reader.offset
	return counts, nil
}

// resolve returns the file of the conversation: the path it was listed with when that is still a
// conversation file of the projects folder, else the file found by its identifier. Looking it up
// reads every project folder, which a long history makes slow.
func resolve(dir string, conv history.Conversation) (string, error) {
	path := conv.Path
	if path != "" && filepath.Base(path) == conv.ID+extension && filepath.Dir(filepath.Dir(path)) == filepath.Clean(dir) {
		if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
			return path, nil
		}
	}
	return locate(dir, conv.ID)
}

// locate returns the file of the conversation with this identifier; when several project folders
// hold one, the most recently written.
func locate(dir, id string) (string, error) {
	if !executor.ValidConversationID(id) {
		return "", fmt.Errorf("find %q: %w", id, history.ErrConversationNotFound)
	}
	paths, err := filepath.Glob(filepath.Join(globEscape(dir), "*", id+extension))
	if err != nil {
		return "", fmt.Errorf("find %s: %w", id, err)
	}
	found, latest := "", time.Time{}
	for _, path := range paths {
		info, err := os.Stat(path)
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		if found == "" || info.ModTime().After(latest) {
			found, latest = path, info.ModTime()
		}
	}
	if found == "" {
		return "", fmt.Errorf("find %s: %w", id, history.ErrConversationNotFound)
	}
	return found, nil
}

// globEscape escapes the characters filepath.Match reads as a pattern.
func globEscape(path string) string {
	var b strings.Builder
	for _, r := range path {
		if strings.ContainsRune(`*?[\`, r) {
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func firstOf(values ...string) string {
	for _, v := range values {
		if v != "" {
			return v
		}
	}
	return ""
}
