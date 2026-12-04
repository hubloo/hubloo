package sessionservice

import (
	"context"
	"errors"
	"fmt"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
)

// What Resume leaves for after the start runs in the background, bounded per session and a few
// sessions at a time: the service listens as soon as the state of its sessions is right, whatever
// their number, their folders or their repositories.
const (
	// FollowTimeout bounds the start of the following of the git state of one session, which reads
	// its folder and runs git there, whether Resume or a command starts it.
	FollowTimeout = 30 * time.Second
	// RecoverTimeout bounds the recovery of one session, the start of its agent included.
	RecoverTimeout = 2 * time.Minute
	// followers is how many sessions start being followed at once.
	followers = 4
	// recoverers is how many sessions recover at once in the background.
	recoverers = 2
)

// recovery is what is left to do for a session Resume found: start its agent again, or drop the
// question its agent waited an answer for. A command on the session runs it first, so that
// nothing the user does comes before it.
type recovery struct {
	userID string
	sess   *hubloov1.Session
	// fn recovers the session.
	fn func(ctx context.Context)
	// started tells whether a goroutine runs fn; guarded by the mu of the service.
	started bool
	// done is closed once fn returned.
	done chan struct{}
}

// Resume puts the sessions found when the service starts back on their feet. It only marks those
// whose agent was at work as interrupted and prunes the old commands and menus; the rest runs in the
// background once it returns: the following of every session not archived, and the recovery of
// those that need one. The agents that were at work start again and go on with the turn the stop
// cut short, and the questions of the others, whose agent no longer waits for them, are dropped:
// such an agent is started again only for the messages queued behind its question.
func (s *service) Resume(ctx context.Context) error {
	users, err := s.users.List(ctx)
	if err != nil {
		return fmt.Errorf("list the users to resume their sessions: %w", err)
	}
	var follows []func(context.Context)
	var recoveries []*recovery
	for _, u := range users {
		s.prune(ctx, u.ID)
		sessions, err := s.sessions.List(ctx, u.ID, true)
		if err != nil {
			return fmt.Errorf("list the sessions to resume: %w", err)
		}
		for _, sess := range sessions {
			if !sess.GetArchived() || keptSite(sess) {
				follows = append(follows, func(ctx context.Context) { s.followLater(ctx, u.ID, sess.GetId()) })
			}
			if r := s.interrupt(ctx, u.ID, sess); r != nil {
				recoveries = append(recoveries, r)
			}
		}
	}
	s.mu.Lock()
	if s.closing {
		s.mu.Unlock()
		return nil
	}
	for _, r := range recoveries {
		s.recoveries[r.sess.GetId()] = r
	}
	recovers := make([]func(context.Context), len(recoveries))
	for i, r := range recoveries {
		recovers[i] = func(context.Context) { s.claim(r) }
	}
	s.inBackground(recoverers, 0, recovers)
	s.inBackground(followers, s.followTimeout, follows)
	s.mu.Unlock()
	s.prunePeriodically()
	return nil
}

// inBackground runs jobs in the background, limit at a time, each bounded by timeout when it is
// not zero, until Shutdown; the caller holds mu, and the service is not closing.
func (s *service) inBackground(limit int, timeout time.Duration, jobs []func(context.Context)) {
	if len(jobs) == 0 {
		return
	}
	ctx := s.backgroundCtx
	slots := make(chan struct{}, limit)
	s.background.Go(func() {
		for _, job := range jobs {
			select {
			case slots <- struct{}{}:
			case <-ctx.Done():
				return
			}
			s.background.Go(func() {
				defer func() { <-slots }()
				jobCtx, cancel := ctx, context.CancelFunc(func() {})
				if timeout > 0 {
					jobCtx, cancel = context.WithTimeout(ctx, timeout)
				}
				defer cancel()
				job(jobCtx)
			})
		}
	})
}

// followLater has the inspector follow a session Resume found, as it is now: a session archived
// meanwhile is left alone, but for a worksite it kept, and one deleted while the inspector started
// following it is unfollowed.
func (s *service) followLater(ctx context.Context, userID, sessionID string) {
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil || sess.GetArchived() && !keptSite(sess) {
		return
	}
	s.follow(ctx, userID, sess)
	if _, err := s.sessions.Get(context.WithoutCancel(ctx), userID, sessionID); errors.Is(err, session.ErrNotFound) {
		s.inspector.Unfollow(sessionID)
	}
}

// interrupt marks a session whose agent was at work as interrupted, drops the question the agent
// of another waited an answer for, and returns what is left to do for it in the background; nil
// when nothing is.
func (s *service) interrupt(ctx context.Context, userID string, sess *hubloov1.Session) *recovery {
	r := &recovery{userID: userID, sess: sess, done: make(chan struct{})}
	switch {
	case active(sess.GetState()) && !sess.GetArchived():
		// An agent that works, or that a stop of the service or a crash left interrupted, stopped in
		// the middle of a turn; one that was starting had not begun any.
		cut := sess.GetState() != hubloov1.SessionState_SESSION_STATE_STARTING
		if _, err := s.change(ctx, userID, sess.GetId(), "", func(sess *hubloov1.Session) bool {
			sess.State = hubloov1.SessionState_SESSION_STATE_INTERRUPTED
			sess.PendingPermissions = nil
			return true
		}); err != nil {
			s.log.Error().Err(err).Str("session_id", sess.GetId()).Msg("record that the session was interrupted")
			return nil
		}
		r.fn = func(ctx context.Context) {
			s.resume(ctx, userID, sess.GetId(), hubloov1.NoticeKind_NOTICE_KIND_RESUMED_AFTER_RESTART, cut)
		}
	case len(sess.GetPendingPermissions()) > 0 || active(sess.GetState()):
		if !s.dropQuestion(ctx, userID, sess) {
			return nil
		}
		r.fn = func(ctx context.Context) { s.giveQueuedAgain(ctx, userID, sess.GetId()) }
	default:
		return nil
	}
	return r
}

// claim runs a recovery unless a goroutine already does.
func (s *service) claim(r *recovery) {
	s.mu.Lock()
	if r.started || s.closing {
		s.mu.Unlock()
		return
	}
	r.started = true
	s.mu.Unlock()
	s.runRecovery(r)
}

// runRecovery runs a recovery within its timeout, and forgets it.
func (s *service) runRecovery(r *recovery) {
	ctx, cancel := context.WithTimeout(s.backgroundCtx, s.recoverTimeout)
	defer cancel()
	defer func() {
		s.mu.Lock()
		delete(s.recoveries, r.sess.GetId())
		s.mu.Unlock()
		close(r.done)
	}()
	r.fn(ctx)
}

// recovered waits until the recovery Resume left for a session of the user, if any, has run,
// running it now when it waits for its turn, so that a command on the session comes after it. The
// session of another user is left alone: the command finds no session.
func (s *service) recovered(ctx context.Context, userID, sessionID string) error {
	s.mu.Lock()
	r := s.recoveries[sessionID]
	if r == nil || r.userID != userID {
		s.mu.Unlock()
		return nil
	}
	if !r.started {
		if s.closing {
			s.mu.Unlock()
			return ErrShuttingDown
		}
		r.started = true
		s.background.Go(func() { s.runRecovery(r) })
	}
	s.mu.Unlock()
	select {
	case <-r.done:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("wait for the session to recover: %w", ctx.Err())
	}
}

// dropQuestion settles a session found when the service starts whose agent no longer runs: the
// question it waited an answer for is lost, which its conversation says. It tells whether messages
// may wait in the queue behind the question, for an agent started again for them.
func (s *service) dropQuestion(ctx context.Context, userID string, sess *hubloov1.Session) bool {
	asked := false
	err := s.journal.run(ctx, userID, func(w *work) error {
		current, err := w.get(sess.GetId())
		if err != nil {
			return err
		}
		asked = len(current.GetPendingPermissions()) > 0 && !current.GetArchived()
		if len(current.GetPendingPermissions()) > 0 {
			if err := w.notice(sess.GetId(), &hubloov1.Notice{Kind: hubloov1.NoticeKind_NOTICE_KIND_QUESTION_LOST}); err != nil {
				return err
			}
		}
		if !settle(current) {
			return nil
		}
		return w.update(current)
	})
	if err != nil {
		s.log.Error().Err(err).Str("session_id", sess.GetId()).Msg("drop the question of a stopped agent")
		return false
	}
	return asked
}

// giveQueuedAgain gives the messages the user queued behind a lost question to an agent started
// again for them. They stay queued in the conversation until it started, for the next start to
// find should the service stop first.
func (s *service) giveQueuedAgain(ctx context.Context, userID, sessionID string) {
	unlock := s.starting.lock(sessionID)
	defer unlock()
	s.mu.Lock()
	closing := s.closing
	s.mu.Unlock()
	if closing {
		return
	}
	if queued, err := s.queued(ctx, userID, sessionID); err != nil || !queued {
		if err != nil {
			s.log.Error().Err(err).Str("session_id", sessionID).Msg("look for the messages queued behind a lost question")
		}
		return
	}
	s.startWithQueue(ctx, userID, sessionID, nil, false)
}
