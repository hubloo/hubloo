package claudecode_test

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/historytest"
)

// seeder writes conversations the way the executor does: one folder per working directory, one
// line per entry, each line written whole.
type seeder struct {
	dir string

	mu    sync.Mutex
	count int
	convs map[string]seeded
}

type seeded struct {
	path   string
	cwd    string
	parent string
}

func newSeeder(dir string) *seeder {
	return &seeder{dir: dir, convs: map[string]seeded{}}
}

// projectFolder is the name of the folder of a working directory.
func projectFolder(cwd string) string {
	return strings.NewReplacer("/", "-", ".", "-").Replace(cwd)
}

func (s *seeder) Create(t *testing.T, id, cwd string, messages ...historytest.Message) {
	t.Helper()
	path := filepath.Join(s.dir, projectFolder(cwd), id+".jsonl")
	require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o700))
	s.mu.Lock()
	s.convs[id] = seeded{path: path, cwd: cwd}
	s.mu.Unlock()
	queued := fmt.Sprintf(`{"type":"queue-operation","operation":"enqueue","timestamp":%q,"sessionId":%q}`+"\n",
		time.Now().UTC().Format(time.RFC3339Nano), id)
	s.write(t, id, os.O_CREATE|os.O_EXCL|os.O_WRONLY, queued, messages)
}

func (s *seeder) Append(t *testing.T, id string, messages ...historytest.Message) {
	t.Helper()
	s.write(t, id, os.O_APPEND|os.O_WRONLY, "", messages)
}

func (s *seeder) Rewrite(t *testing.T, id string, messages ...historytest.Message) {
	t.Helper()
	s.write(t, id, os.O_TRUNC|os.O_WRONLY, "", messages)
}

func (s *seeder) AppendSubagent(t *testing.T, id, agentID string, messages ...historytest.Message) {
	t.Helper()
	s.mu.Lock()
	conv := s.convs[id]
	s.mu.Unlock()
	path := filepath.Join(strings.TrimSuffix(conv.path, ".jsonl"), "subagents", "agent-"+agentID+".jsonl")
	require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o700))
	var b strings.Builder
	for _, msg := range messages {
		s.mu.Lock()
		s.count++
		uuid := fmt.Sprintf("f0000000-0000-4000-8000-%012d", s.count)
		s.mu.Unlock()
		data, err := json.Marshal(map[string]any{
			"isSidechain": true,
			"agentId":     agentID,
			"cwd":         conv.cwd,
			"sessionId":   id,
			"type":        string(msg.Role),
			"message":     map[string]any{"role": string(msg.Role), "content": msg.Text},
			"uuid":        uuid,
			"timestamp":   time.Now().UTC().Format(time.RFC3339Nano),
		})
		require.NoError(t, err)
		b.Write(data)
		b.WriteString("\n")
	}
	file, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	require.NoError(t, err)
	_, err = file.WriteString(b.String())
	require.NoError(t, err)
	require.NoError(t, file.Close())
}

func (s *seeder) write(t *testing.T, id string, flags int, head string, messages []historytest.Message) {
	t.Helper()
	s.mu.Lock()
	conv := s.convs[id]
	var b strings.Builder
	b.WriteString(head)
	for _, msg := range messages {
		s.count++
		uuid := fmt.Sprintf("e0000000-0000-4000-8000-%012d", s.count)
		b.WriteString(line(t, id, conv, uuid, msg))
		conv.parent = uuid
	}
	s.convs[id] = conv
	s.mu.Unlock()
	file, err := os.OpenFile(conv.path, flags, 0o600)
	require.NoError(t, err)
	_, err = file.WriteString(b.String())
	require.NoError(t, err)
	require.NoError(t, file.Close())
}

func line(t *testing.T, id string, conv seeded, uuid string, msg historytest.Message) string {
	t.Helper()
	var content any = msg.Text
	if msg.Role == history.RoleAssistant {
		content = []map[string]string{{"type": "text", "text": msg.Text}}
	}
	var parent any
	if conv.parent != "" {
		parent = conv.parent
	}
	data, err := json.Marshal(map[string]any{
		"parentUuid":  parent,
		"isSidechain": false,
		"userType":    "external",
		"entrypoint":  "cli",
		"cwd":         conv.cwd,
		"sessionId":   id,
		"version":     "2.4.0",
		"gitBranch":   "main",
		"type":        string(msg.Role),
		"message":     map[string]any{"role": string(msg.Role), "content": content},
		"uuid":        uuid,
		"timestamp":   time.Now().UTC().Format(time.RFC3339Nano),
	})
	require.NoError(t, err)
	return string(data) + "\n"
}

// fixtures copies the projects folder of testdata into a temporary folder.
func fixtures(t *testing.T) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "projects")
	require.NoError(t, os.CopyFS(dir, os.DirFS(filepath.Join("testdata", "projects"))))
	return dir
}

// writeFile writes a conversation file of the folder of a project.
func writeFile(t *testing.T, dir, project, name, content string) string {
	t.Helper()
	path := filepath.Join(dir, project, name)
	require.NoError(t, os.MkdirAll(filepath.Dir(path), 0o700))
	require.NoError(t, os.WriteFile(path, []byte(content), 0o600))
	return path
}

func fileSize(t *testing.T, path string) int64 {
	t.Helper()
	info, err := os.Stat(path)
	require.NoError(t, err)
	return info.Size()
}

// transcript is what a read gathers, the cursor of the main file as an offset.
type transcript struct {
	Entries   []history.Entry
	Malformed int
	Skipped   int
	Offset    int64
}

func read(ctx context.Context, source history.Source, id string, offset int64) (transcript, error) {
	entries, result, err := historytest.ReadAll(ctx, source, id, history.Cursor{"": offset})
	return transcript{Entries: entries, Malformed: result.Malformed, Skipped: result.Skipped, Offset: result.Cursor[""]}, err
}
