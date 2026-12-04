package gitcli

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"sync"
	"time"

	"github.com/hubloo/hubloo/internal/workspace"
)

// maxBackoff is the longest a folder whose git timed out goes without git.
const maxBackoff = 5 * time.Minute

// gates lets one git command at a time run in each folder, and none for a while in a folder whose
// git timed out: a repository that holds git (a named pipe git reads, a lock, a hung file system)
// would otherwise pile up a git per reader, each until its timeout, again and again.
type gates struct {
	// first is the wait after a first timeout; it doubles with each timeout in a row.
	first time.Duration

	mu    sync.Mutex
	byDir map[string]*gate
}

// gate is the turn of git in one folder.
type gate struct {
	// turn holds a token while git runs in the folder.
	turn chan struct{}
	// users counts the calls that wait for the turn or hold it, guarded by the mutex of gates.
	users int
	// backoff and until say how long the folder goes without git after its last timeout, and
	// until when; guarded by the mutex of gates.
	backoff time.Duration
	until   time.Time
}

func newGates(first time.Duration) *gates {
	return &gates{first: first, byDir: map[string]*gate{}}
}

// enter waits for the turn of git in dir, and returns the function that gives it back with the
// outcome of git. It fails at once while dir backs off from a timeout, and once ctx is done.
func (g *gates) enter(ctx context.Context, dir string) (func(err error), error) {
	dir = filepath.Clean(dir)
	g.mu.Lock()
	g.prune()
	gt := g.byDir[dir]
	if gt == nil {
		gt = &gate{turn: make(chan struct{}, 1)}
		g.byDir[dir] = gt
	}
	gt.users++
	g.mu.Unlock()
	select {
	case gt.turn <- struct{}{}:
	case <-ctx.Done():
		g.leave(dir, gt, false, nil)
		return nil, fmt.Errorf("wait for git in %s: %w", dir, ctx.Err())
	}
	// The call ahead may have timed out while this one waited.
	g.mu.Lock()
	wait := time.Until(gt.until)
	g.mu.Unlock()
	if wait > 0 {
		<-gt.turn
		g.leave(dir, gt, false, nil)
		return nil, fmt.Errorf("git in %s waits %s after a timeout: %w", dir, wait.Round(time.Second), workspace.ErrGitTimeout)
	}
	return func(err error) {
		// The outcome is recorded before the turn is given back: the call that takes it next
		// reads a timeout of this one.
		g.leave(dir, gt, true, err)
		<-gt.turn
	}, nil
}

// leave forgets a call of gt, and records how its git went when it ran: a timeout grows the
// backoff, an answer of git resets it, and a call cut short by its caller tells nothing.
func (g *gates) leave(dir string, gt *gate, ran bool, err error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	gt.users--
	switch {
	case !ran:
	case errors.Is(err, workspace.ErrGitTimeout):
		gt.backoff = min(max(2*gt.backoff, g.first), maxBackoff)
		gt.until = time.Now().Add(gt.backoff)
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
	default:
		gt.backoff, gt.until = 0, time.Time{}
	}
	if gt.users == 0 && gt.backoff == 0 {
		delete(g.byDir, dir)
	}
}

// prune forgets the folders no call uses whose last timeout is long past: a folder no longer read,
// or whose git answers again. A timeout keeps its folder for maxBackoff after its wait, so that
// the next timeout of a folder that keeps timing out waits longer still. It runs under the mutex.
func (g *gates) prune() {
	now := time.Now()
	for dir, gt := range g.byDir {
		if gt.users == 0 && now.After(gt.until.Add(maxBackoff)) {
			delete(g.byDir, dir)
		}
	}
}
