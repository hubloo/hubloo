package claudecode

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"path/filepath"
	"sort"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/history"
)

// The watcher polls rather than subscribing to the file system: kqueue, the only notification
// of macOS reachable without cgo, holds a descriptor per file, and a long history exhausts them.
type watcher struct {
	opts Options
	log  zerolog.Logger
}

// NewWatcher returns the Watcher of the configured projects folder.
func NewWatcher(cfg config.Config, log zerolog.Logger) history.Watcher {
	return NewWatcherWithOptions(Options{Dir: cfg.ClaudeProjectsDir}, log)
}

// NewWatcherWithOptions returns the Watcher of opts.Dir.
func NewWatcherWithOptions(opts Options, log zerolog.Logger) history.Watcher {
	return &watcher{opts: opts.withDefaults(), log: log}
}

// IsLive refuses a path outside the projects folder: it comes from the storage of the service, and
// only the history is the watcher's to look at.
func (w *watcher) IsLive(_ context.Context, conv history.Conversation) (bool, error) {
	path := conv.Path
	if path == "" {
		located, err := locate(w.opts.Dir, conv.ID)
		if err != nil {
			return false, err
		}
		path = located
	}
	if rel, err := filepath.Rel(w.opts.Dir, path); err != nil || !filepath.IsLocal(rel) {
		return false, fmt.Errorf("inspect %s: %w", path, history.ErrConversationNotFound)
	}
	files, err := statConversation(path)
	if errors.Is(err, fs.ErrNotExist) {
		return false, fmt.Errorf("inspect %s: %w", path, history.ErrConversationNotFound)
	}
	if err != nil {
		return false, err
	}
	return w.opts.Now().Sub(files.modTime()) < w.opts.LiveWindow, nil
}

// Watch compares the files of the conversations, sub-agents included, at every interval with
// what it saw before. The files there when the watch starts are known already; once a projects
// folder missing at the start appears, its conversations are new.
func (w *watcher) Watch(ctx context.Context) (<-chan history.Change, error) {
	known, err := scanTree(w.opts.Dir)
	if err != nil {
		return nil, fmt.Errorf("watch %s: %w", w.opts.Dir, err)
	}
	changes := make(chan history.Change, 64)
	go w.poll(ctx, known, changes)
	return changes, nil
}

func (w *watcher) poll(ctx context.Context, known map[string]convFiles, changes chan<- history.Change) {
	defer close(changes)
	ticker := time.NewTicker(w.opts.Interval)
	defer ticker.Stop()
	held := map[string]bool{}
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		current, err := scanTree(w.opts.Dir)
		if err != nil {
			w.log.Warn().Err(err).Msg("watch the history")
			continue
		}
		var found []history.Change
		found, known, held = look(known, held, current)
		for _, change := range found {
			select {
			case changes <- change:
			case <-ctx.Done():
				return
			}
		}
	}
}

// look compares a look at the history with the known conversations and returns the changes, the
// conversations now known and those held back. A conversation seen for the first time is held
// back, out of the known ones, and reported created only when the next look sees it again: the
// process that created it, such as the service starting a session, has a whole interval to record
// it as its own before an import claims it.
func look(known map[string]convFiles, held map[string]bool, current map[string]convFiles) ([]history.Change, map[string]convFiles, map[string]bool) {
	var changes []history.Change
	nextHeld := map[string]bool{}
	for _, change := range diff(known, current) {
		if change.Kind == history.ChangeCreated && !held[change.Path] {
			nextHeld[change.Path] = true
			continue
		}
		changes = append(changes, change)
	}
	nextKnown := make(map[string]convFiles, len(current))
	for path, files := range current {
		if !nextHeld[path] {
			nextKnown[path] = files
		}
	}
	return changes, nextKnown, nextHeld
}

// modTime is when any file of the conversation was last written.
func (c convFiles) modTime() time.Time {
	latest := c.main.modTime
	for _, agent := range c.agents {
		if agent.modTime.After(latest) {
			latest = agent.modTime
		}
	}
	return latest
}

func (c convFiles) differs(other convFiles) bool {
	if c.main.differs(other.main) || len(c.agents) != len(other.agents) {
		return true
	}
	for id, agent := range c.agents {
		if previous, ok := other.agents[id]; !ok || agent.differs(previous) {
			return true
		}
	}
	return false
}

// diff returns the conversations that appeared or changed from before to after, in the order of
// their paths.
func diff(before, after map[string]convFiles) []history.Change {
	var changes []history.Change
	for path, state := range after {
		previous, ok := before[path]
		switch {
		case !ok:
			changes = append(changes, history.Change{Kind: history.ChangeCreated, ConversationID: conversationID(path), Path: path})
		case state.differs(previous):
			changes = append(changes, history.Change{Kind: history.ChangeAppended, ConversationID: conversationID(path), Path: path})
		}
	}
	sort.Slice(changes, func(i, j int) bool { return changes[i].Path < changes[j].Path })
	return changes
}
