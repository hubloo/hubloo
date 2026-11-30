package fsnotify

import (
	"errors"
	"fmt"
	"sync"

	"github.com/rs/zerolog"
	"golang.org/x/sys/unix"
)

// watchOpen opens a path to watch it; a variable, for the tests to hang.
var watchOpen = unix.Open

// notifier watches each path through a kqueue, by itself: a folder tells that an entry was
// added, removed or renamed in it, and the entries are never opened. A watcher that opens every
// entry of a folder, as the kqueue backend of fsnotify does, would hang on a mount point that
// sleeps or a folder macOS guards, anywhere in a working tree.
type notifier struct {
	log zerolog.Logger
	kq  int
	// wake is a pipe whose write end, once closed, stops run.
	wake [2]int
	out  chan event
	// finished is closed once run has returned.
	finished chan struct{}

	mu    sync.Mutex
	fds   map[string]int
	paths map[int]string
}

// noteFlags are the changes a watched path reports: an entry added, removed or renamed in a
// folder, a file written, and the path itself removed, renamed or unmounted.
const noteFlags = unix.NOTE_WRITE | unix.NOTE_EXTEND | unix.NOTE_DELETE | unix.NOTE_RENAME | unix.NOTE_REVOKE

func newNotifier(log zerolog.Logger) (*notifier, error) {
	kq, err := unix.Kqueue()
	if err != nil {
		return nil, fmt.Errorf("open a kqueue: %w", err)
	}
	unix.CloseOnExec(kq)
	n := &notifier{
		log: log, kq: kq, out: make(chan event), finished: make(chan struct{}),
		fds: map[string]int{}, paths: map[int]string{},
	}
	if err := unix.Pipe(n.wake[:]); err != nil {
		_ = unix.Close(kq)
		return nil, fmt.Errorf("open the pipe of a kqueue: %w", err)
	}
	unix.CloseOnExec(n.wake[0])
	unix.CloseOnExec(n.wake[1])
	var ev unix.Kevent_t
	unix.SetKevent(&ev, n.wake[0], unix.EVFILT_READ, unix.EV_ADD|unix.EV_ENABLE)
	if _, err := unix.Kevent(kq, []unix.Kevent_t{ev}, nil, nil); err != nil {
		n.closeFDs()
		return nil, fmt.Errorf("register the pipe of a kqueue: %w", err)
	}
	go n.run()
	return n, nil
}

// add watches path; adding a path already watched does nothing.
func (n *notifier) add(path string) error {
	n.mu.Lock()
	_, ok := n.fds[path]
	n.mu.Unlock()
	if ok {
		return nil
	}
	fd, err := watchOpen(path, unix.O_EVTONLY|unix.O_CLOEXEC|unix.O_NONBLOCK, 0)
	if err != nil {
		return fmt.Errorf("open %s: %w", path, err)
	}
	var ev unix.Kevent_t
	unix.SetKevent(&ev, fd, unix.EVFILT_VNODE, unix.EV_ADD|unix.EV_CLEAR|unix.EV_ENABLE)
	ev.Fflags = noteFlags
	if _, err := unix.Kevent(n.kq, []unix.Kevent_t{ev}, nil, nil); err != nil {
		_ = unix.Close(fd)
		return fmt.Errorf("watch %s: %w", path, err)
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	if _, ok := n.fds[path]; ok {
		// Added meanwhile by another call.
		_ = unix.Close(fd)
		return nil
	}
	n.fds[path], n.paths[fd] = fd, path
	return nil
}

// remove stops watching path.
func (n *notifier) remove(path string) {
	n.mu.Lock()
	fd, ok := n.fds[path]
	delete(n.fds, path)
	delete(n.paths, fd)
	n.mu.Unlock()
	if ok {
		// Closing the file drops its watch from the kqueue.
		_ = unix.Close(fd)
	}
}

// events delivers the changes, and is closed by close.
func (n *notifier) events() <-chan event {
	return n.out
}

// run delivers the changes of the watched paths until the write end of wake is closed.
func (n *notifier) run() {
	defer close(n.finished)
	defer close(n.out)
	buf := make([]unix.Kevent_t, 64)
	for {
		count, err := unix.Kevent(n.kq, nil, buf, nil)
		if errors.Is(err, unix.EINTR) {
			continue
		}
		if err != nil {
			n.log.Warn().Err(err).Msg("read the kqueue")
			return
		}
		for _, ev := range buf[:count] {
			fd := int(ev.Ident) //nolint:gosec // a file descriptor
			if fd == n.wake[0] {
				return
			}
			n.mu.Lock()
			path, ok := n.paths[fd]
			n.mu.Unlock()
			if !ok {
				continue
			}
			n.out <- event{path: path, gone: ev.Fflags&(unix.NOTE_DELETE|unix.NOTE_RENAME|unix.NOTE_REVOKE) != 0}
		}
	}
}

// close stops watching every path, once run has returned.
func (n *notifier) close() {
	_ = unix.Close(n.wake[1])
	<-n.finished
	n.mu.Lock()
	for _, fd := range n.fds {
		_ = unix.Close(fd)
	}
	clear(n.fds)
	clear(n.paths)
	n.mu.Unlock()
	_ = unix.Close(n.wake[0])
	_ = unix.Close(n.kq)
}

// closeFDs closes the kqueue and its pipe of a notifier that did not start.
func (n *notifier) closeFDs() {
	_ = unix.Close(n.wake[0])
	_ = unix.Close(n.wake[1])
	_ = unix.Close(n.kq)
}
