package system

import (
	"io/fs"
	"syscall"
	"time"
)

// identity returns the inode of a file and when it last changed.
func identity(info fs.FileInfo) (uint64, time.Time) {
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return 0, time.Time{}
	}
	return st.Ino, time.Unix(st.Ctimespec.Unix())
}
