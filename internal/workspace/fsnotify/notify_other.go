//go:build !darwin

package fsnotify

import (
	"fmt"

	notify "github.com/fsnotify/fsnotify"
	"github.com/rs/zerolog"
)

// notifier watches the paths through fsnotify, whose watch of a folder opens none of its
// entries outside macOS.
type notifier struct {
	log      zerolog.Logger
	fsw      *notify.Watcher
	out      chan event
	finished chan struct{}
}

func newNotifier(log zerolog.Logger) (*notifier, error) {
	fsw, err := notify.NewWatcher()
	if err != nil {
		return nil, fmt.Errorf("watch the files: %w", err)
	}
	n := &notifier{log: log, fsw: fsw, out: make(chan event), finished: make(chan struct{})}
	go n.run()
	return n, nil
}

// add watches path; adding a path already watched does nothing.
func (n *notifier) add(path string) error {
	return n.fsw.Add(path) //nolint:wrapcheck // read back by paths
}

// remove stops watching path.
func (n *notifier) remove(path string) {
	// The path may be gone already, and its watch with it.
	_ = n.fsw.Remove(path)
}

// events delivers the changes, and is closed by close.
func (n *notifier) events() <-chan event {
	return n.out
}

func (n *notifier) run() {
	defer close(n.finished)
	defer close(n.out)
	for {
		select {
		case ev, ok := <-n.fsw.Events:
			if !ok {
				return
			}
			// Reading a file can change its attributes, and git reads the index each time
			// the state is read: following them would read the state forever.
			if ev.Op == notify.Chmod {
				continue
			}
			n.out <- event{path: ev.Name, gone: ev.Has(notify.Remove) || ev.Has(notify.Rename)}
		case err, ok := <-n.fsw.Errors:
			if !ok {
				return
			}
			n.log.Warn().Err(err).Msg("watch the files")
		}
	}
}

// close stops watching every path, once run has returned.
func (n *notifier) close() {
	_ = n.fsw.Close()
	<-n.finished
}
