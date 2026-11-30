package sessionservice

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
)

// foldersResolvedFile marks, in the data directory, that the sessions made before the service
// resolved their folder have been given the folder their link leads to.
const foldersResolvedFile = "folders-resolved"

// FolderTimeout bounds the resolution of the folder of one session: a mount that sleeps or went
// stale may hold it for long.
const FolderTimeout = 2 * time.Second

// FolderResolver gives, once per data directory, the sessions made with a folder named through a
// symbolic link the folder it leads to, as a new session is given. It runs in the background and
// skips the archived sessions; a folder it could not resolve in time leaves the work to the next
// start.
type FolderResolver struct {
	journal  journal
	sessions session.SessionRepository
	users    user.UserRepository
	marker   string
	timeout  time.Duration
	log      zerolog.Logger

	cancel context.CancelFunc
	wg     sync.WaitGroup
}

// NewFolderResolver returns the FolderResolver of the data directory dir.
func NewFolderResolver(
	s store.Store, b bus.Bus, sessions session.SessionRepository, users user.UserRepository, dir string,
	timeout time.Duration, log zerolog.Logger,
) *FolderResolver {
	return &FolderResolver{
		journal: journal{store: s, bus: b}, sessions: sessions, users: users,
		marker: filepath.Join(dir, foldersResolvedFile), timeout: timeout, log: log,
	}
}

// Start resolves the folders in the background, unless it was done already.
func (r *FolderResolver) Start(context.Context) error {
	if _, err := os.Stat(r.marker); err == nil {
		return nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	r.cancel = cancel
	r.wg.Go(func() {
		if err := r.Run(ctx); err != nil && !errors.Is(err, context.Canceled) {
			r.log.Warn().Err(err).Msg("resolve the folders of the sessions")
		}
	})
	return nil
}

// Stop stops the resolution and waits for it.
func (r *FolderResolver) Stop(context.Context) error {
	if r.cancel != nil {
		r.cancel()
	}
	r.wg.Wait()
	return nil
}

// Run resolves the folders of the sessions that are not archived, and records that it is done
// when every folder got an answer in time.
func (r *FolderResolver) Run(ctx context.Context) error {
	users, err := r.users.List(ctx)
	if err != nil {
		return fmt.Errorf("list the users: %w", err)
	}
	complete := true
	for _, u := range users {
		sessions, err := r.sessions.List(ctx, u.ID, false)
		if err != nil {
			return fmt.Errorf("list the sessions: %w", err)
		}
		for _, sess := range sessions {
			if err := ctx.Err(); err != nil {
				return err //nolint:wrapcheck // the cancellation as it is
			}
			if !r.resolve(ctx, u.ID, sess) {
				complete = false
			}
		}
	}
	if !complete {
		return nil
	}
	if err := os.WriteFile(r.marker, nil, 0o600); err != nil {
		return fmt.Errorf("record that the folders are resolved: %w", err)
	}
	return nil
}

// resolve moves a session to the folder its link leads to, and tells whether its folder got an
// answer in time.
func (r *FolderResolver) resolve(ctx context.Context, userID string, sess *hubloov1.Session) bool {
	given := sess.GetCwd()
	if given == "" {
		return true
	}
	resolved := make(chan string, 1)
	go func() { resolved <- resolveFolder(given) }()
	var cwd string
	select {
	case cwd = <-resolved:
	case <-time.After(r.timeout):
		r.log.Warn().Str("session_id", sess.GetId()).Msg("the folder of a session takes too long to resolve")
		return false
	case <-ctx.Done():
		return false
	}
	if cwd == given {
		return true
	}
	err := r.journal.run(ctx, userID, func(w *work) error {
		current, err := w.get(sess.GetId())
		if err != nil || current.GetCwd() != given {
			return err
		}
		current.Cwd = cwd
		return w.update(current)
	})
	if err != nil {
		r.log.Warn().Err(err).Str("session_id", sess.GetId()).Msg("resolve the folder of a session")
	}
	return true
}
