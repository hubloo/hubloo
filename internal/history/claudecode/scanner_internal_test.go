package claudecode

import (
	"fmt"
	"math/rand/v2"
	"os"
	"path/filepath"
	"sort"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

const recentWindow = time.Hour

// tree writes a history under a temporary projects folder.
type tree struct {
	t   *testing.T
	dir string
}

func newTree(t *testing.T) tree {
	t.Helper()
	return tree{t: t, dir: t.TempDir()}
}

func (f tree) path(rel string) string { return filepath.Join(f.dir, filepath.FromSlash(rel)) }

// append appends a line to the file rel, created with its folders when missing.
func (f tree) append(rel string) {
	f.t.Helper()
	path := f.path(rel)
	require.NoError(f.t, os.MkdirAll(filepath.Dir(path), 0o700))
	file, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	require.NoError(f.t, err)
	_, err = file.WriteString(`{"type":"user"}` + "\n")
	require.NoError(f.t, err)
	require.NoError(f.t, file.Close())
}

// age makes the files or folders rel written long before the recent window, as a conversation
// left alone; the folders holding them keep their times.
func (f tree) age(rels ...string) {
	f.t.Helper()
	past := time.Now().Add(-3 * recentWindow)
	for _, rel := range rels {
		require.NoError(f.t, os.Chtimes(f.path(rel), past, past))
	}
}

func (f tree) modTime(rel string) time.Time {
	f.t.Helper()
	info, err := os.Stat(f.path(rel))
	require.NoError(f.t, err)
	return info.ModTime()
}

func (f tree) scanner() *scanner {
	f.t.Helper()
	s := newScanner(Options{Dir: f.dir, RecentWindow: recentWindow, Now: time.Now})
	_, err := s.look(nil)
	require.NoError(f.t, err)
	return s
}

func (f tree) look(s *scanner, force ...string) found {
	f.t.Helper()
	forced := map[string]bool{}
	for _, rel := range force {
		forced[f.path(rel)] = true
	}
	got, err := s.look(forced)
	require.NoError(f.t, err)
	return got
}

func (f tree) found(created, appended []string) found {
	paths := func(rels []string) []string {
		var out []string
		for _, rel := range rels {
			out = append(out, f.path(rel))
		}
		sort.Strings(out)
		return out
	}
	return found{created: paths(created), appended: paths(appended)}
}

func TestLookFindsAConversationGrowingThoughItsFolderStays(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	s := f.scanner()
	folder := f.modTime("-p")

	f.append("-p/a.jsonl")

	require.Equal(t, folder, f.modTime("-p"), "a file growing leaves its folder as it was")
	assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), f.look(s))
	assert.Equal(t, found{}, f.look(s))
}

func TestLookFindsNewConversationsAndProjects(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	f.age("-p/a.jsonl")
	s := f.scanner()

	f.append("-p/b.jsonl")
	f.append("-q/c.jsonl")

	assert.Equal(t, f.found([]string{"-p/b.jsonl", "-q/c.jsonl"}, nil), f.look(s))
	assert.True(t, s.has(f.path("-q/c.jsonl")))
}

func TestLookFindsTheProjectsFolderAppearing(t *testing.T) {
	f := newTree(t)
	f.dir = filepath.Join(f.dir, "projects")
	s := f.scanner()

	f.append("-p/a.jsonl")

	assert.Equal(t, f.found([]string{"-p/a.jsonl"}, nil), f.look(s))
}

func TestLookFindsTheSubagentsOfAConversationLeftAlone(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	require.NoError(t, os.Mkdir(f.path("-p/a"), 0o700))
	f.age("-p/a.jsonl")
	s := f.scanner()

	steps := []string{
		"-p/a/subagents/agent-x.jsonl",
		"-p/a/subagents/agent-y.jsonl",
		"-p/a/subagents/workflows/wf_1/agent-z.jsonl",
		"-p/a/subagents/workflows/wf_1/agent-w.jsonl",
		"-p/a/subagents/workflows/wf_2/agent-z.jsonl",
	}
	for _, rel := range steps {
		f.append(rel)
		f.age(rel)

		assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), f.look(s), rel)
	}
	assert.Len(t, s.projects[f.path("-p")].convs[f.path("-p/a.jsonl")].files.agents, len(steps))
}

func TestLookFindsTheSessionFolderOfAConversationAppearing(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	f.age("-p/a.jsonl")
	s := f.scanner()

	f.append("-p/a/subagents/agent-x.jsonl")
	f.age("-p/a/subagents/agent-x.jsonl")

	assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), f.look(s))
	require.NoError(t, os.RemoveAll(f.path("-p/a")))
	assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), f.look(s), "its sub-agents gone")
}

func TestLookFindsASubagentGrowing(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	f.append("-p/a/subagents/agent-x.jsonl")
	s := f.scanner()

	f.append("-p/a/subagents/agent-x.jsonl")

	assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), f.look(s))
}

func TestLookLeavesAConversationLeftAloneToTheSweep(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	f.age("-p/a.jsonl")
	s := f.scanner()

	f.append("-p/a.jsonl")
	unseen := f.look(s)
	swept, err := s.sweep()
	require.NoError(t, err)
	f.append("-p/a.jsonl")

	assert.Equal(t, found{}, unseen, "a look stats only the files written recently")
	assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), swept)
	assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), f.look(s), "resumed, it is recent again")
}

func TestLookStatsTheConversationsItIsAskedTo(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	f.age("-p/a.jsonl")
	s := f.scanner()

	f.append("-p/a.jsonl")

	assert.Equal(t, f.found(nil, []string{"-p/a.jsonl"}), f.look(s, "-p/a.jsonl"))
}

func TestLookForgetsWhatIsGone(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	f.append("-q/b.jsonl")
	s := f.scanner()

	require.NoError(t, os.Remove(f.path("-p/a.jsonl")))
	require.NoError(t, os.RemoveAll(f.path("-q")))
	gone := f.look(s)
	f.append("-p/a.jsonl")

	assert.Equal(t, found{}, gone)
	assert.False(t, s.has(f.path("-p/a.jsonl")))
	assert.False(t, s.has(f.path("-q/b.jsonl")))
	assert.Equal(t, f.found([]string{"-p/a.jsonl"}, nil), f.look(s), "back, it is new again")
}

func TestLookKeepsAFolderItCannotRead(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	s := f.scanner()
	require.NoError(t, os.Chmod(f.dir, 0o300))
	t.Cleanup(func() { _ = os.Chmod(f.dir, 0o700) })
	f.append("-q/b.jsonl")

	_, err := s.look(nil)

	require.Error(t, err)
	assert.True(t, s.has(f.path("-p/a.jsonl")))
	require.NoError(t, os.Chmod(f.dir, 0o700))
	assert.Equal(t, f.found([]string{"-q/b.jsonl"}, nil), f.look(s))
}

func TestLookListsAgainAFolderListedInTheSecondItMoved(t *testing.T) {
	f := newTree(t)
	f.append("-p/a.jsonl")
	f.age("-p/a.jsonl")
	s := f.scanner()
	folder := f.modTime("-p")

	f.append("-p/b.jsonl")
	require.NoError(t, os.Chtimes(f.path("-p"), folder, folder), "a time kept in whole seconds does not move")

	assert.Equal(t, f.found([]string{"-p/b.jsonl"}, nil), f.look(s))
}

func TestLookReadsNoFolderWhileNothingMoves(t *testing.T) {
	f := newTree(t)
	const projects, convs = 20, 50
	for p := range projects {
		for c := range convs {
			rel := fmt.Sprintf("-p%d/c%d.jsonl", p, c)
			f.append(rel)
			f.age(rel)
		}
		f.age(fmt.Sprintf("-p%d", p))
	}
	f.age(".")
	s := f.scanner()

	allocs := testing.AllocsPerRun(10, func() { _, _ = s.look(nil) })

	assert.Less(t, allocs, float64(10*projects), "a stat per folder, nothing per file")
}

// TestLookFindsWhatAFullScanFinds writes at random as the executor does, every file recent, and
// checks that each look finds what comparing two full scans finds.
func TestLookFindsWhatAFullScanFinds(t *testing.T) {
	f := newTree(t)
	rng := rand.New(rand.NewPCG(1, 2))
	var convs, agents []string
	newConv := func() {
		rel := fmt.Sprintf("-p%d/c%d.jsonl", rng.IntN(4), len(convs))
		convs = append(convs, rel)
		f.append(rel)
	}
	newConv()
	s := f.scanner()
	before, err := scanTree(f.dir)
	require.NoError(t, err)
	for round := range 300 {
		for range 1 + rng.IntN(3) {
			conv := convs[rng.IntN(len(convs))]
			session := conv[:len(conv)-len(extension)]
			switch op := rng.IntN(8); {
			case op == 0:
				newConv()
			case op == 1:
				agent := fmt.Sprintf("%s/subagents/agent-%d.jsonl", session, len(agents))
				agents = append(agents, agent)
				f.append(agent)
			case op == 2:
				agent := fmt.Sprintf("%s/subagents/workflows/wf_%d/agent-%d.jsonl", session, rng.IntN(2), len(agents))
				agents = append(agents, agent)
				f.append(agent)
			case op == 3 && len(agents) > 0:
				agent := agents[rng.IntN(len(agents))]
				if _, err := os.Stat(f.path(agent)); err == nil {
					f.append(agent)
				}
			case op == 4 && len(convs) > 1:
				require.NoError(t, os.RemoveAll(f.path(session)))
				require.NoError(t, os.RemoveAll(f.path(conv)))
			default:
				if _, err := os.Stat(f.path(conv)); err == nil {
					f.append(conv)
				}
			}
		}

		got := f.look(s)
		after, err := scanTree(f.dir)
		require.NoError(t, err)

		require.Equal(t, compare(before, after), got, "round %d", round)
		before = after
	}
}

// compare is what changed from one full scan to the next.
func compare(before, after map[string]convFiles) found {
	var f found
	for path, files := range after {
		previous, ok := before[path]
		switch {
		case !ok:
			f.created = append(f.created, path)
		case files.differs(previous):
			f.appended = append(f.appended, path)
		}
	}
	sort.Strings(f.created)
	sort.Strings(f.appended)
	return f
}
