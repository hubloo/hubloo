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
// Watching a folder tells only that an entry was added or removed, as its modification time does,
// never that a file grew; and the files written recently, the only ones a look stats, are few
// enough for a stat to cost less than keeping a descriptor on each.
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

// Watch looks at the history at every interval, through a scanner that reads again only what may
// have changed, and reports what changed since the look before. The files there when the watch
// starts are known already; once a projects folder missing at the start appears, its
// conversations are new.
func (w *watcher) Watch(ctx context.Context) (<-chan history.Change, error) {
	s := newScanner(w.opts)
	if _, err := s.look(nil); err != nil {
		return nil, fmt.Errorf("watch %s: %w", w.opts.Dir, err)
	}
	changes := make(chan history.Change, 64)
	go w.poll(ctx, s, changes)
	return changes, nil
}

func (w *watcher) poll(ctx context.Context, s *scanner, changes chan<- history.Change) {
	defer close(changes)
	timer := time.NewTimer(w.pace(s, nil, false))
	defer timer.Stop()
	held := map[string]bool{}
	swept := w.opts.Now()
	for {
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
		}
		var (
			f   found
			err error
		)
		if w.opts.Now().Sub(swept) >= w.opts.SweepInterval {
			f, err = s.sweep()
			swept = w.opts.Now()
		} else {
			f, err = s.look(held)
		}
		var reported []history.Change
		if err != nil {
			w.log.Warn().Err(err).Msg("watch the history")
		} else {
			reported, held = hold(held, f, s.has)
		}
		for _, change := range reported {
			select {
			case changes <- change:
			case <-ctx.Done():
				return
			}
		}
		timer.Reset(w.pace(s, held, len(reported) > 0))
	}
}

// pace is how long to wait before the next look: the interval while a conversation is being
// written, one is held back or the last look found something, the idle interval otherwise.
func (w *watcher) pace(s *scanner, held map[string]bool, reported bool) time.Duration {
	if reported || len(held) > 0 || w.opts.Now().Sub(s.latest) < w.opts.LiveWindow {
		return w.opts.Interval
	}
	return w.opts.IdleInterval
}

// hold turns what a look found into the changes to report, in the order of their paths, and
// returns the conversations now held back. A conversation seen for the first time is held back
// and reported created only when the next look sees it still there: the process that created it,
// such as the service starting a session, has a whole interval to record it as its own before an
// import claims it. exists tells whether the look saw a conversation.
func hold(held map[string]bool, f found, exists func(path string) bool) ([]history.Change, map[string]bool) {
	var changes []history.Change
	for path := range held {
		if exists(path) {
			changes = append(changes, history.Change{Kind: history.ChangeCreated, ConversationID: conversationID(path), Path: path})
		}
	}
	for _, path := range f.appended {
		if !held[path] {
			changes = append(changes, history.Change{Kind: history.ChangeAppended, ConversationID: conversationID(path), Path: path})
		}
	}
	next := make(map[string]bool, len(f.created))
	for _, path := range f.created {
		next[path] = true
	}
	sort.Slice(changes, func(i, j int) bool { return changes[i].Path < changes[j].Path })
	return changes, next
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
