//go:build !darwin && !linux

package system

import (
	"io/fs"
	"time"
)

// identity says nothing of a file on a platform whose stat this package does not read.
func identity(fs.FileInfo) (uint64, time.Time) {
	return 0, time.Time{}
}
