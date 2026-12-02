package config

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// userRecordTimeout bounds the read of the user record.
const userRecordTimeout = 2 * time.Second

// userShell returns the login shell the user record of the account names, as getpwuid reads it,
// and never the SHELL of the environment, which launchd sets on its own; empty when the record
// cannot be read or names no absolute path. Without cgo, the record is read by a command of the
// system: id -P on macOS, through Open Directory, getent elsewhere.
func userShell() string {
	ctx, cancel := context.WithTimeout(context.Background(), userRecordTimeout)
	defer cancel()
	name, args := "getent", []string{"passwd", strconv.Itoa(os.Getuid())}
	if runtime.GOOS == "darwin" {
		name, args = "/usr/bin/id", []string{"-P"}
	}
	out, err := exec.CommandContext(ctx, name, args...).Output() //nolint:gosec // a command of the system, chosen above
	if err != nil {
		return ""
	}
	return shellOfRecord(string(out))
}

// shellOfRecord returns the shell of an entry of the password database, its last field, when it
// is an absolute path.
func shellOfRecord(entry string) string {
	line, _, _ := strings.Cut(strings.TrimSpace(entry), "\n")
	fields := strings.Split(line, ":")
	if len(fields) < 7 {
		return ""
	}
	shell := strings.TrimSpace(fields[len(fields)-1])
	if !filepath.IsAbs(shell) {
		return ""
	}
	return shell
}
