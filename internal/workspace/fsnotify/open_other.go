//go:build !darwin

package fsnotify

import "golang.org/x/sys/unix"

// openPath says whether path opens for reading without blocking.
func openPath(path string) bool {
	fd, err := unix.Open(path, unix.O_RDONLY|unix.O_CLOEXEC|unix.O_NONBLOCK, 0)
	if err != nil {
		return false
	}
	_ = unix.Close(fd)
	return true
}
