package gitcli

import (
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestParseStatus(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		out  string
		want status
	}{
		"empty": {"", status{}},
		"a branch with upstream": {
			"# branch.oid 0123456789abcdef\x00# branch.head main\x00# branch.upstream origin/main\x00# branch.ab +2 -3\x00",
			status{oid: "0123456789abcdef", branch: "main", upstream: "origin/main", ahead: 2, behind: 3},
		},
		"unborn": {"# branch.oid (initial)\x00# branch.head main\x00", status{oid: "(initial)", branch: "main"}},
		"detached": {
			"# branch.oid abcdef0\x00# branch.head (detached)\x00",
			status{oid: "abcdef0", branch: "(detached)"},
		},
		"untracked files, spaces and newlines kept": {
			"# branch.head main\x00? a b.txt\x00? line\nbreak\x00",
			status{branch: "main", untracked: []string{"a b.txt", "line\nbreak"}},
		},
		"changed and renamed entries skipped": {
			"1 .M N... 100644 100644 100644 abc abc a.txt\x002 R. N... 100644 100644 100644 abc abc R100 new\x00? old\x00u UU N... 1 2 3 4 a b c x\x00? real\x00",
			status{untracked: []string{"real"}},
		},
		"unknown headers ignored": {"# stash 3\x00# branch.head x\x00", status{branch: "x"}},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			got, err := parseStatus(tc.out)
			require.NoError(t, err)
			assert.Equal(t, tc.want, got)
		})
	}
}

func TestParseStatusRefusesABadAheadBehind(t *testing.T) {
	t.Parallel()
	for _, ab := range []string{"", "+1", "1 -2", "+1 2", "+x -2", "+1 -y"} {
		_, err := parseStatus("# branch.ab " + ab + "\x00")
		require.Error(t, err, ab)
	}
}

func TestParseNumstat(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		out            string
		added, removed int
	}{
		"empty":              {"", 0, 0},
		"one file":           {"3\t1\ta.txt\n", 3, 1},
		"several files":      {"3\t1\ta.txt\n10\t0\tb/c.go\n0\t7\td\n", 13, 8},
		"binary file":        {"-\t-\timage.png\n2\t2\ta.txt\n", 2, 2},
		"no trailing line":   {"1\t2\ta.txt", 1, 2},
		"blank lines":        {"\n1\t1\ta\n\n", 1, 1},
		"rename":             {"4\t2\told.txt => new.txt\n", 4, 2},
		"braced rename":      {"1\t0\tsrc/{a => b}/x.go\n", 1, 0},
		"tab in quoted path": {"1\t1\t\"a\\tb\"\n", 1, 1},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			added, removed, err := parseNumstat(tc.out)
			require.NoError(t, err)
			assert.Equal(t, tc.added, added)
			assert.Equal(t, tc.removed, removed)
		})
	}
}

func TestParseNumstatRefusesAStrangeLine(t *testing.T) {
	t.Parallel()
	for _, out := range []string{"nope\n", "1\t2\n", "x\t1\ta\n", "1\tx\ta\n", "-1\t0\ta\n"} {
		_, _, err := parseNumstat(out)
		require.Error(t, err, out)
	}
}

func TestDefaultBranch(t *testing.T) {
	t.Parallel()
	cases := map[string]struct{ refs, want string }{
		"nothing":                  {"", ""},
		"origin/HEAD":              {"refs/remotes/origin/HEAD\x00refs/remotes/origin/trunk\nrefs/remotes/origin/main\x00\n", "trunk"},
		"main without origin/HEAD": {"refs/remotes/origin/main\x00\nrefs/remotes/origin/master\x00\n", "main"},
		"master alone":             {"refs/remotes/origin/master\x00\n", "master"},
		"a dangling origin/HEAD":   {"refs/remotes/origin/HEAD\x00\n", ""},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			assert.Equal(t, tc.want, defaultBranch(tc.refs))
		})
	}
}

func TestCountLines(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		content string
		want    int
	}{
		"empty":                      {"", 0},
		"one line":                   {"a\n", 1},
		"no trailing newline":        {"a\nb", 2},
		"only newlines":              {"\n\n\n", 3},
		"binary":                     {"a\x00b\n", 0},
		"nul after the sniffed part": {strings.Repeat("a", binarySniff) + "\x00\n", 1},
		"large text":                 {strings.Repeat("line\n", 20000), 20000},
		"nul late in a large file":   {strings.Repeat("x\n", 20000) + "\x00", 20001},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			got, err := countLines(strings.NewReader(tc.content))
			require.NoError(t, err)
			assert.Equal(t, tc.want, got)
		})
	}
}

type failingReader struct{}

func (failingReader) Read([]byte) (int, error) { return 0, errors.New("disk gone") }

func TestCountLinesReportsAReadError(t *testing.T) {
	t.Parallel()
	_, err := countLines(io.MultiReader(strings.NewReader("a\n"), failingReader{}))
	require.ErrorContains(t, err, "disk gone")
}

func TestExitCodeOfAnotherError(t *testing.T) {
	t.Parallel()
	assert.Equal(t, -1, exitCode(errors.New("other")))
	assert.Equal(t, 2, exitCode(&exitError{code: 2}))
}
