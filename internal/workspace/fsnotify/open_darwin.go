package fsnotify

import "golang.org/x/sys/unix"

// opens says whether path opens the way the notify watcher opens it, for events only.
func opens(path string) bool {
	fd, err := unix.Open(path, unix.O_EVTONLY|unix.O_CLOEXEC|unix.O_NONBLOCK, 0)
	if err != nil {
		return false
	}
	_ = unix.Close(fd)
	return true
}
