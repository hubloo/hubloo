package claudecode

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/executor"
	"github.com/hubloo/hubloo/internal/session"
)

const (
	// recordedLines is how many lines of a conversation are read for the folder it was recorded
	// in: the first entries that carry one come early.
	recordedLines = 64
	// maxRecordedLine is the longest line read for it; a longer one ends the search.
	maxRecordedLine = 4 << 20
	// configDirVariable names the configuration folder of Claude Code, whose projects folder keeps
	// the conversations.
	configDirVariable = "CLAUDE_CONFIG_DIR"
)

// ValidConversationID tells whether id can name the file of a conversation: neither empty, nor a
// path, nor a pattern.
func ValidConversationID(id string) bool {
	return id != "" && id != "." && id != ".." && !strings.ContainsAny(id, `/\*?[]`)
}

// projectFolder returns the name Claude Code gives the folder of the conversations of a working
// directory: every character but an ASCII letter or digit becomes a dash, /tmp/x is -tmp-x.
func projectFolder(cwd string) string {
	return strings.Map(func(r rune) rune {
		if r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' {
			return r
		}
		return '-'
	}, cwd)
}

// projectsDir returns the projects folder the agent of spec keeps its conversations in: that of the
// configuration folder the session gives its agent, else that of the service.
func (c *claudeCode) projectsDir(spec executor.Spec) string {
	if dir := spec.Settings.GetEnv()[configDirVariable]; dir != "" {
		return filepath.Join(dir, "projects")
	}
	return c.options.ProjectsDir
}

// placement is where an agent starts: the session it resumes, or the identifier a new one takes,
// and the folder it works in.
type placement struct {
	resume, newID, cwd string
	err                error
}

// where returns the session the agent of spec resumes, the identifier a new one takes and the
// folder it starts in. The search of the conversation is bounded by the lookup timeout and ctx:
// past either, the agent starts as spec says.
func (c *claudeCode) where(ctx context.Context, spec executor.Spec) (resume, newID, cwd string, err error) {
	if spec.Resume == "" && spec.AgentSessionID == "" {
		return "", "", spec.Cwd, nil
	}
	found := make(chan placement, 1)
	go func() { found <- c.place(spec) }()
	timer := time.NewTimer(c.options.LookupTimeout)
	defer timer.Stop()
	var p placement
	select {
	case p = <-found:
	case <-timer.C:
		p = unplaced(spec)
	case <-ctx.Done():
		p = unplaced(spec)
	}
	return p.resume, p.newID, p.cwd, p.err
}

// unplaced is where the agent of spec starts when its conversation could not be looked for.
func unplaced(spec executor.Spec) placement {
	if spec.Resume != "" {
		return placement{resume: spec.Resume, cwd: spec.Cwd}
	}
	return placement{newID: spec.AgentSessionID, cwd: spec.Cwd}
}

// place looks for the conversation of spec. A new session whose conversation already exists, as
// when its agent started it but the service never heard of it, is resumed: Claude Code refuses to
// start a session again under an identifier in use.
//
// Claude Code looks a conversation up in the project folder of its working directory only, while
// the session keeps its folder resolved through its symbolic links: a conversation recorded under
// /tmp/x lies in -tmp-x, which an agent started in /private/tmp/x misses. Its agent is then
// started in the folder the conversation was recorded in, the same folder under another name. A
// conversation to resume found nowhere in a projects folder that could be read fails with
// ErrConversationNotFound, since the agent would fail to resume it.
func (c *claudeCode) place(spec executor.Spec) placement {
	id := spec.Resume
	if id == "" {
		id = spec.AgentSessionID
	}
	paths, inCwd, known := findConversation(c.projectsDir(spec), spec.Cwd, id)
	switch {
	case inCwd:
		return placement{resume: id, cwd: spec.Cwd}
	case len(paths) == 0 && spec.Resume == "":
		return placement{newID: id, cwd: spec.Cwd}
	case len(paths) == 0 && known:
		return placement{err: fmt.Errorf("resume %s: %w", id, executor.ErrConversationNotFound)}
	}
	resolved := session.ResolveFolder(spec.Cwd)
	for _, path := range paths {
		recorded := recordedCwd(path)
		if recorded != "" && recorded != spec.Cwd && session.ResolveFolder(recorded) == resolved {
			return placement{resume: id, cwd: recorded}
		}
	}
	return placement{resume: id, cwd: spec.Cwd}
}

// findConversation looks for the file of the conversation id in the projects folder: first in the
// project folder of cwd, where it tells inCwd and nothing else, then in every project folder. known
// tells whether the projects folder could be read: a conversation not found in one that could not
// may still exist.
func findConversation(projects, cwd, id string) (paths []string, inCwd, known bool) {
	if projects == "" {
		return nil, false, false
	}
	if !ValidConversationID(id) {
		return nil, false, true
	}
	name := id + ".jsonl"
	if cwd != "" && isFile(filepath.Join(projects, projectFolder(cwd), name)) {
		return nil, true, true
	}
	entries, err := os.ReadDir(projects)
	if err != nil {
		return nil, false, false
	}
	for _, entry := range entries {
		if path := filepath.Join(projects, entry.Name(), name); isFile(path) {
			paths = append(paths, path)
		}
	}
	return paths, false, true
}

// isFile tells whether path is a regular file.
func isFile(path string) bool {
	info, err := os.Lstat(path)
	return err == nil && info.Mode().IsRegular()
}

// recordedCwd returns the working directory the first entries of a conversation were recorded in,
// empty when none says it.
func recordedCwd(path string) string {
	f, err := os.Open(path) //nolint:gosec // a conversation of the projects folder of Claude Code
	if err != nil {
		return ""
	}
	defer func() { _ = f.Close() }()
	lines := bufio.NewScanner(f)
	lines.Buffer(make([]byte, 0, 64<<10), maxRecordedLine)
	for range recordedLines {
		if !lines.Scan() {
			return ""
		}
		var entry struct {
			Cwd string `json:"cwd"`
		}
		if json.Unmarshal(lines.Bytes(), &entry) == nil && entry.Cwd != "" {
			return entry.Cwd
		}
	}
	return ""
}
