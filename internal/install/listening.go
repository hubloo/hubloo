package install

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"strings"
	"time"
)

// errorPrefix starts the line the command writes on its stderr, which is the log of the job, when
// the service fails.
const errorPrefix = "hubloo: "

// startingMessage is the first line a process of the service logs.
const startingMessage = "starting"

// mark is where the log stood before the service started: what the log holds past it was written
// since.
type mark struct {
	// file is the log marked; nil when there was none.
	file   fs.FileInfo
	offset int64
}

// logMark marks the end of the log at path.
func logMark(path string) (mark, error) {
	info, err := os.Stat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return mark{}, nil
	}
	if err != nil {
		return mark{}, fmt.Errorf("read the log %s: %w", path, err)
	}
	return mark{file: info, offset: info.Size()}, nil
}

// logLine is what the service logs, in JSON, of a listener it opens.
type logLine struct {
	Message string `json:"message"`
	Address string `json:"address"`
}

// listening is what the log said of the listeners so far.
type listening struct {
	// started tells whether a new process said it starts: an error before it is the one of the old
	// process, stopping.
	started         bool
	socket, network string
}

// waitListening reads the log at path past from until the service says it listens on its socket,
// and on a network address too when network is set, and returns the addresses. A log the service
// moved aside as it started is read from the start of the new one. It fails as soon as the log
// says a process that started could not run, and when ctx is done.
func waitListening(ctx context.Context, path string, from mark, network bool, poll time.Duration) ([]string, error) {
	var (
		seen    listening
		pending []byte
	)
	ticker := time.NewTicker(poll)
	defer ticker.Stop()
	for {
		read, err := readPast(path, &from)
		if err != nil {
			return nil, err
		}
		pending = append(pending, read...)
		for {
			end := bytes.IndexByte(pending, '\n')
			if end < 0 {
				break
			}
			line := string(pending[:end])
			pending = pending[end+1:]
			if failure, ok := strings.CutPrefix(line, errorPrefix); ok {
				if seen.started {
					return nil, fmt.Errorf("the service could not start: %s: %w", failure, ErrNotStarted)
				}
				continue
			}
			seen.read(line)
		}
		if seen.socket != "" && (!network || seen.network != "") {
			if network {
				return []string{seen.socket, seen.network}, nil
			}
			return []string{seen.socket}, nil
		}
		select {
		case <-ctx.Done():
			return nil, fmt.Errorf("the service did not say it listens (%w), see %s: %w", ctx.Err(), path, ErrNotStarted)
		case <-ticker.C:
		}
	}
}

// read notes the process that a line of the log says starts, or the listener it says it opened.
func (l *listening) read(line string) {
	var entry logLine
	if json.Unmarshal([]byte(line), &entry) != nil {
		return
	}
	switch entry.Message {
	case startingMessage:
		*l = listening{started: true}
		return
	case "listening":
	default:
		return
	}
	if strings.HasPrefix(entry.Address, "unix:") {
		l.socket = entry.Address
	} else if entry.Address != "" {
		l.network = entry.Address
	}
}

// readPast returns what the log at path holds past from, and moves from to its end. A log that
// is another file than the one marked, or shorter, is read from its start.
func readPast(path string, from *mark) ([]byte, error) {
	f, err := os.Open(path) //nolint:gosec // the log of the job
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read the log %s: %w", path, err)
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	if err != nil {
		return nil, fmt.Errorf("read the log %s: %w", path, err)
	}
	if from.file == nil || !os.SameFile(from.file, info) || info.Size() < from.offset {
		*from = mark{file: info}
	}
	if _, err := f.Seek(from.offset, io.SeekStart); err != nil {
		return nil, fmt.Errorf("read the log %s: %w", path, err)
	}
	read, err := io.ReadAll(f)
	if err != nil {
		return nil, fmt.Errorf("read the log %s: %w", path, err)
	}
	from.offset += int64(len(read))
	return read, nil
}
