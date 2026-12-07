// Package workspace knows the folder a session works in: its git state, read through the
// GitRepository, and the changes of that state, followed by a Watcher.
package workspace

import (
	"context"
	"errors"
	"time"
)

var (
	// ErrNotARepository is returned when a folder holds no git repository.
	ErrNotARepository = errors.New("NOT_A_REPOSITORY")
	// ErrUnknownRevision is returned when a revision names no commit of the repository.
	ErrUnknownRevision = errors.New("UNKNOWN_REVISION")
	// ErrDirectoryNotFound is returned when the folder of a workspace does not exist.
	ErrDirectoryNotFound = errors.New("DIRECTORY_NOT_FOUND")
	// ErrGitNotFound is returned when the git binary of the machine cannot be run.
	ErrGitNotFound = errors.New("GIT_NOT_FOUND")
	// ErrGitTimeout is returned when reading the git state takes longer than it is allowed to.
	ErrGitTimeout = errors.New("GIT_TIMEOUT")
	// ErrWatcherClosed is returned when a closed Watcher is asked to watch.
	ErrWatcherClosed = errors.New("WATCHER_CLOSED")
)

// State is the git state of a folder. It holds only comparable fields, so two states compare
// with ==.
type State struct {
	// IsRepo tells whether the folder is inside the working tree of a git repository; every
	// other field is empty when it is not.
	IsRepo bool
	// Root is the top of the working tree.
	Root string
	// GitDir is the git directory of the working tree: <common>/worktrees/<name> for a linked
	// worktree.
	GitDir string
	// CommonDir is the git directory shared by every worktree of the repository.
	CommonDir string
	// Branch is the current branch, empty when HEAD is detached.
	Branch string
	// Detached tells whether HEAD points at a commit rather than a branch.
	Detached bool
	// Head is the short sha of HEAD, empty before the first commit.
	Head string
	// Worktree is the name of the linked worktree, empty in the main worktree.
	Worktree string
	// Upstream is the branch the current branch tracks (origin/feat), empty without one.
	Upstream string
	// Ahead counts the commits of HEAD not in Upstream or, without an upstream, not in the
	// default branch of origin: the commits still to push.
	Ahead int
	// Behind counts the commits of Upstream not in HEAD; zero without an upstream.
	Behind int
	// Added counts the lines added and not committed, the untracked files included.
	Added int
	// Removed counts the lines removed and not committed.
	Removed int
	// DefaultBranch is the default branch of origin (main), empty when unknown.
	DefaultBranch string
	// Remote is the normalized URL of origin (github.com/owner/repo): the identity of the
	// project. Empty without origin, or when origin is no hosting server (NormalizeRemoteURL).
	Remote string
	// RemoteName is the name of the repository of origin as its URL writes it (RepoA), shown
	// where Remote may be lowercased; empty when Remote is (RemoteName).
	RemoteName string
}

// Commit is a commit of a branch.
type Commit struct {
	// SHA is the full sha.
	SHA string
	// ShortSHA is the abbreviated sha git shows.
	ShortSHA string
	// Subject is the first line of the message.
	Subject string
	// Time is when it was committed.
	Time time.Time
}

// FileChange is what changed in one file of a folder.
type FileChange struct {
	// Path is the file, relative to the root of the repository; the new path of a renamed file.
	Path string
	// Status is one of added, modified, deleted, renamed and untracked.
	Status string
	// Added and Removed are the lines the change adds and removes; zero for a binary file.
	Added, Removed int
	// Diff is the change as a unified diff; empty for a binary file.
	Diff string
}

// MaxChangedFiles is the most files GitRepository.Changes returns: past that, the folder holds a
// generated or vendored tree, and a file by file view of it shows nothing useful.
const MaxChangedFiles = 500

// ChangedFiles are the files of a folder that changed, as GitRepository.Changes returns them.
type ChangedFiles struct {
	// Files are the files, in the order of their paths, MaxChangedFiles at most.
	Files []FileChange
	// Truncated tells that more files changed than Files holds.
	Truncated bool
}

// The statuses of a FileChange.
const (
	StatusAdded     = "added"
	StatusModified  = "modified"
	StatusDeleted   = "deleted"
	StatusRenamed   = "renamed"
	StatusUntracked = "untracked"
)

// GitRepository reads the git state of folders.
type GitRepository interface {
	// State returns the git state of dir. A folder outside any repository is no error: its
	// state says IsRepo false.
	State(ctx context.Context, dir string) (State, error)
	// Locate returns where dir lies in git: of its State, only IsRepo, Root, GitDir, CommonDir,
	// Worktree, Branch, Detached, DefaultBranch, Remote and RemoteName, without reading its
	// changes, so that it answers quickly in a large repository, and even while its State backs
	// off after a timeout. A folder outside any repository is no error: its state says IsRepo
	// false.
	Locate(ctx context.Context, dir string) (State, error)
	// Origin returns the URL of origin of the repository of dir as its configuration writes it,
	// for a tool that clones the repository as the user reaches it; empty without origin, and
	// ErrNotARepository outside a repository. The URL may carry credentials: it is never logged,
	// stored nor shown.
	Origin(ctx context.Context, dir string) (string, error)
	// Commits returns the commits of HEAD in dir that are not in base, newest first, at most
	// limit of them (all when limit is zero or less). An empty base returns the history of
	// HEAD.
	Commits(ctx context.Context, dir, base string, limit int) ([]Commit, error)
	// Changes returns the files of the repository of folder that differ from where the branch
	// left the default branch of origin, or from HEAD without origin: the commits of the
	// branch, the uncommitted changes and the untracked files, in the order of their paths.
	// When paths are given, only the files at or under them (relative to the root of the
	// repository) are returned. It returns MaxChangedFiles of them at most, the files git tracks
	// before the untracked ones, and says Truncated when more differ.
	Changes(ctx context.Context, folder string, paths ...string) (ChangedFiles, error)
}

// Change is a new git state of a watched folder.
type Change struct {
	// Dir is the folder, as given to Watch.
	Dir string
	// State is its new state.
	State State
}

// Watcher follows the git state of folders and tells when it changes.
type Watcher interface {
	// Watch starts following dir and returns its current state. Watching a folder twice
	// follows it once; each Watch needs its Unwatch. A state that cannot be read yet (a folder
	// still to be created, a repository git refuses) returns its error, yet the folder is
	// followed all the same, its state delivered once it can be read: that Watch needs its
	// Unwatch too. Only ErrWatcherClosed follows nothing. A folder deleted while followed has
	// the state of a folder outside any repository until it comes back.
	Watch(ctx context.Context, dir string) (State, error)
	// Unwatch stops following dir once every Watch of it has its Unwatch.
	Unwatch(dir string)
	// Poke reads the state of dir again at once, after something may have changed it: an
	// agent finishing a tool, for example. It does nothing for a folder not watched.
	Poke(dir string)
	// Changes delivers the states that differ from the last one delivered or returned by Watch.
	// It is closed by Close.
	Changes() <-chan Change
	// Close stops following every folder and waits until the watching has stopped.
	Close() error
}
