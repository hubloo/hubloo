package runner

import (
	"fmt"
	"os"
	"strings"
	"sync"
	"time"
)

// stderrFile is the developer file that holds the text the runners write on stderr. That text can
// hold a prompt, so it never goes to the logs of the service: it goes to this file, readable by its
// owner alone, which is moved aside to path.1 once it grows past max, so that it never holds more
// than twice max.
type stderrFile struct {
	path string
	max  int64

	mu sync.Mutex
}

// write appends the text of block, written by the runner of pid, as one entry.
func (f *stderrFile) write(pid int, block stderrBlock) error {
	var entry strings.Builder
	fmt.Fprintf(&entry, "--- %s pid %d, %d lines\n", block.started.UTC().Format(time.RFC3339Nano), pid, block.lines)
	for _, line := range block.text {
		entry.WriteString(line)
		entry.WriteByte('\n')
	}
	if block.dropped > 0 {
		fmt.Fprintf(&entry, "--- %d lines dropped\n", block.dropped)
	}

	f.mu.Lock()
	defer f.mu.Unlock()
	if info, err := os.Stat(f.path); err == nil && info.Size() >= f.max {
		if err := os.Rename(f.path, f.path+".1"); err != nil {
			return fmt.Errorf("rotate the stderr file of the runners: %w", err)
		}
	}
	file, err := os.OpenFile(f.path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return fmt.Errorf("open the stderr file of the runners: %w", err)
	}
	// A file created beforehand may be readable by others, and it holds prompts.
	if err := file.Chmod(0o600); err != nil {
		_ = file.Close()
		return fmt.Errorf("restrict the stderr file of the runners: %w", err)
	}
	if _, err := file.WriteString(entry.String()); err != nil {
		_ = file.Close()
		return fmt.Errorf("write the stderr file of the runners: %w", err)
	}
	if err := file.Close(); err != nil {
		return fmt.Errorf("close the stderr file of the runners: %w", err)
	}
	return nil
}
