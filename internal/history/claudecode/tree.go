package claudecode

import (
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

// agentPrefix starts the name of the file of a sub-agent, after which comes its identifier.
const agentPrefix = "agent-"

// workflowPrefix starts the name of the folder of a workflow, whose sub-agents write their files
// in it rather than beside the others.
const workflowPrefix = "wf_"

// fileState is what a stat tells of a conversation file: enough to see that it changed.
type fileState struct {
	size    int64
	modTime time.Time
}

func (s fileState) differs(other fileState) bool {
	return s.size != other.size || !s.modTime.Equal(other.modTime)
}

// convFiles are the files of a conversation: its main file, and the file of each of its
// sub-agents, under the folder of the session beside it. A sub-agent is keyed by the path of its
// file under the sub-agents folder, without the extension (agent-<id>,
// workflows/wf_<id>/agent-<id>): agents of different workflows may share an identifier.
type convFiles struct {
	main   fileState
	agents map[string]fileState
	paths  map[string]string
}

// size is what the executor wrote for the conversation, in every file.
func (c convFiles) size() int64 {
	size := c.main.size
	for _, agent := range c.agents {
		size += agent.size
	}
	return size
}

// writtenAt is when the executor last wrote any file of the conversation.
func (c convFiles) writtenAt() time.Time {
	latest := c.main.modTime
	for _, agent := range c.agents {
		if agent.modTime.After(latest) {
			latest = agent.modTime
		}
	}
	return latest.UTC()
}

// agentKeys are the sub-agents of the conversation, in a stable order.
func (c convFiles) agentKeys() []string {
	return slices.Sorted(maps.Keys(c.agents))
}

// agentID is the identifier of the sub-agent keyed by key.
func agentID(key string) string {
	return strings.TrimPrefix(path.Base(key), agentPrefix)
}

// subagentsDir is the folder of the files of the sub-agents of the conversation in path.
func subagentsDir(path string) string {
	return filepath.Join(strings.TrimSuffix(path, extension), "subagents")
}

// scanTree stats the conversations of the projects folder, keyed by the path of their main file:
// the files directly inside each project folder, with the files of their sub-agents. It opens one
// folder at a time, so the descriptors it holds do not grow with the history. A missing projects
// folder holds no conversation.
func scanTree(dir string) (map[string]convFiles, error) {
	projects, err := os.ReadDir(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return map[string]convFiles{}, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read the projects folder: %w", err)
	}
	convs := map[string]convFiles{}
	for _, project := range projects {
		if project.IsDir() {
			scanProject(filepath.Join(dir, project.Name()), convs)
		}
	}
	return convs, nil
}

// scanProject adds the conversations of a project folder; a folder that vanished or cannot be
// read holds none. Only the conversations with a session folder may have sub-agents.
func scanProject(dir string, convs map[string]convFiles) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	folders := map[string]bool{}
	for _, entry := range entries {
		if entry.IsDir() {
			folders[entry.Name()] = true
		}
	}
	for _, entry := range entries {
		if !entry.Type().IsRegular() || !strings.HasSuffix(entry.Name(), extension) {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			continue
		}
		path := filepath.Join(dir, entry.Name())
		files := convFiles{main: fileState{size: info.Size(), modTime: info.ModTime()}}
		if folders[conversationID(path)] {
			scanAgents(path, &files, os.ReadDir)
		}
		convs[path] = files
	}
}

// scanAgents stats the files of the sub-agents of the conversation in path: in its sub-agents
// folder, and in the folder of each of its workflows there, each folder listed by list.
func scanAgents(path string, files *convFiles, list func(dir string) ([]os.DirEntry, error)) {
	dir := subagentsDir(path)
	entries, err := list(dir)
	if err != nil {
		return
	}
	files.agents, files.paths = map[string]fileState{}, map[string]string{}
	addAgents(dir, "", entries, files)
	for _, entry := range entries {
		if !entry.IsDir() || entry.Name() != "workflows" {
			continue
		}
		workflows, err := list(filepath.Join(dir, entry.Name()))
		if err != nil {
			continue
		}
		for _, workflow := range workflows {
			if !workflow.IsDir() || !strings.HasPrefix(workflow.Name(), workflowPrefix) {
				continue
			}
			workflowDir := filepath.Join(dir, entry.Name(), workflow.Name())
			if agents, err := list(workflowDir); err == nil {
				addAgents(workflowDir, entry.Name()+"/"+workflow.Name()+"/", agents, files)
			}
		}
	}
}

// addAgents adds the files of sub-agents among the entries of dir, the folder prefix names under
// the sub-agents folder.
func addAgents(dir, prefix string, entries []os.DirEntry, files *convFiles) {
	for _, entry := range entries {
		name := entry.Name()
		if !entry.Type().IsRegular() || !strings.HasPrefix(name, agentPrefix) || !strings.HasSuffix(name, extension) {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			continue
		}
		key := prefix + strings.TrimSuffix(name, extension)
		files.agents[key] = fileState{size: info.Size(), modTime: info.ModTime()}
		files.paths[key] = filepath.Join(dir, name)
	}
}

// statConversation stats the files of the conversation whose main file is path.
func statConversation(path string) (convFiles, error) {
	info, err := os.Stat(path)
	if err != nil {
		return convFiles{}, fmt.Errorf("inspect %s: %w", path, err)
	}
	files := convFiles{main: fileState{size: info.Size(), modTime: info.ModTime()}}
	scanAgents(path, &files, os.ReadDir)
	return files, nil
}

// conversationID is the identifier of the conversation kept in path.
func conversationID(path string) string {
	return strings.TrimSuffix(filepath.Base(path), extension)
}
