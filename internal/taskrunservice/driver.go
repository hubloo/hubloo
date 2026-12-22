package taskrunservice

import (
	"context"
	"errors"
	"fmt"
	"slices"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/taskrun"
)

// Resume leaves nothing of an execution whose session was never opened, as when the service was killed
// while the user launched it: the settings of that session are kept nowhere.
func (s *service) Resume(ctx context.Context) error {
	users, err := s.users.List(ctx)
	if err != nil {
		return fmt.Errorf("list the users to resume their executions: %w", err)
	}
	for _, u := range users {
		s.watch(u.ID)
		left, err := s.left(ctx, u.ID)
		if err != nil {
			return fmt.Errorf("resume the executions: %w", err)
		}
		for _, e := range left.open {
			if e.SessionID != "" {
				continue
			}
			if err := s.engine.change(ctx, u.ID, func(w *work) error {
				if err := w.tx.Executions().Delete(w.ctx, u.ID, e.ID); err != nil {
					return err //nolint:wrapcheck // the error of the repository
				}
				return w.reset(e.TaskID, todo)
			}); err != nil {
				return fmt.Errorf("resume the executions: %w", err)
			}
		}
		if len(left.open) > 0 || len(left.over) > 0 || len(left.messages) > 0 {
			s.kick(u.ID)
		}
	}
	return nil
}

// remains is what the executions of a user may still call for.
type remains struct {
	// open are those under way, and over those that ended and whose sessions are not archived.
	open, over []*taskrun.Execution
	// messages are those no agent was given yet.
	messages []taskrun.Message
}

// left reads what the executions of a user may still call for.
func (s *service) left(ctx context.Context, userID string) (r remains, err error) {
	err = s.engine.read(ctx, userID, func(w *work) (err error) {
		if r.open, err = w.tx.Executions().Open(w.ctx, userID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if r.over, err = w.tx.Executions().Unarchived(w.ctx, userID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		r.messages, err = w.tx.Executions().Undelivered(w.ctx, userID)
		return err //nolint:wrapcheck // the error of the repository
	})
	return r, err
}

func (s *service) Shutdown(ctx context.Context) error { return s.stop(ctx) }

// bringUp brings the executions of a user up to date, then does outside the units of work what they
// call for: sessions to open, messages to give, sessions to archive.
func (s *service) bringUp(ctx context.Context, userID string) {
	left, err := s.left(ctx, userID)
	for _, e := range left.open {
		if err == nil {
			err = s.advance(ctx, userID, e.TaskID)
		}
	}
	if err == nil {
		err = s.act(ctx, userID)
	}
	if err != nil && ctx.Err() == nil {
		s.log.Error().Err(err).Msg("bring the executions up to date")
		s.later(userID, retryAfter)
	}
}

// advance applies what follows from the execution of a task, when something does. It looks first
// without holding back the writers.
func (s *service) advance(ctx context.Context, userID, taskID string) error {
	changes := false
	err := s.engine.read(ctx, userID, func(w *work) error {
		sc, err := w.under(taskID)
		if err != nil || sc == nil {
			return err
		}
		if unplaced := sc.exec.Unplaced(sc.tree); sc.exec.Briefed && len(unplaced) > 0 {
			// One at a time, so that a project has one site however many sub-tasks are about it.
			e := sc.exec.Clone()
			s.do(userID, "site "+e.ID, func(ctx context.Context) error { return s.addSite(ctx, userID, e, unplaced[0]) })
		}
		var soon bool
		if changes, soon = sc.changes(); soon {
			s.later(userID, taskrun.Rest)
		}
		return nil
	})
	if err != nil || !changes {
		return err
	}
	return s.engine.change(ctx, userID, func(w *work) error {
		sc, err := w.under(taskID)
		if err != nil || sc == nil {
			return err
		}
		news, err := sc.advance()
		if err != nil {
			return err
		}
		return sc.tell(news)
	})
}

// under returns the scene of the execution of a task under way, nil without one.
func (w *work) under(taskID string) (*scene, error) {
	e, err := w.open(taskID)
	if err != nil || e == nil {
		return nil, err
	}
	return w.scene(e)
}

// act begins what the executions of a user call for and is not under way yet.
func (s *service) act(ctx context.Context, userID string) error {
	left, err := s.left(ctx, userID)
	if err != nil {
		return err
	}
	for _, e := range left.open {
		if e.SessionID == "" {
			// It is being launched.
			continue
		}
		if !e.Briefed {
			s.do(userID, "brief "+e.ID, func(ctx context.Context) error { return s.brief(ctx, userID, e) })
			continue
		}
		for _, p := range e.Parts {
			if p.State == taskrun.PartStarted && p.SessionID == "" {
				s.do(userID, "open "+e.ID+" "+p.TaskID, func(ctx context.Context) error { return s.openWorker(ctx, userID, e, p.TaskID) })
			}
		}
		for i, r := range e.Reviews {
			if r.State == taskrun.ReviewAsked && r.SessionID == "" {
				s.do(userID, fmt.Sprintf("review %s %d", e.ID, i), func(ctx context.Context) error { return s.openReviewer(ctx, userID, e, r.URL) })
			}
		}
	}
	for _, m := range left.messages {
		if !m.Waits {
			s.do(userID, "deliver "+m.To, func(ctx context.Context) error { return s.deliver(ctx, userID, m.To) })
		}
	}
	for _, e := range left.over {
		if err := s.archive(ctx, userID, e.TaskID); err != nil {
			return err
		}
	}
	return nil
}

// brief gives the driver of an execution its first message, once its site and those of the other
// projects are prepared.
func (s *service) brief(ctx context.Context, userID string, e *taskrun.Execution) error {
	if err := s.sessions.WaitPlaced(ctx, e.SessionID); err != nil {
		return err //nolint:wrapcheck // the error of the sessions
	}
	return s.engine.change(ctx, userID, func(w *work) error {
		sc, err := w.under(e.TaskID)
		if err != nil || sc == nil || sc.exec.Briefed {
			return err
		}
		sc.exec.Briefed = true
		news, err := sc.advance()
		if err != nil {
			return err
		}
		return sc.tell(sc.opening(news))
	})
}

// openWorker opens the session of the agent of a sub-task that starts, with the settings of the driver,
// and keeps its first message. A sub-task whose folder no agent can work in goes back to do.
func (s *service) openWorker(ctx context.Context, userID string, e *taskrun.Execution, taskID string) error {
	var title, dir string
	if err := s.engine.read(ctx, userID, func(w *work) error {
		tree, it, err := w.tree(e.TaskID)
		if err != nil {
			return err
		}
		sub := tree.Task(taskID)
		title, dir = sub.GetTitle(), taskrun.FolderOf(it, sub).GetPath()
		return nil
	}); err != nil {
		return err
	}
	if dir == "" && len(e.Sites) > 0 {
		dir = e.Sites[0].Folder
	}
	opened, err := s.sessions.OpenForTask(ctx, userID, sessionservice.TaskSession{
		CommandID: e.ID + " " + taskID, TaskID: taskID, Role: worker, Title: title, Cwd: dir, From: e.SessionID,
	})
	unusable := errors.Is(err, sessionservice.ErrInvalidArgument)
	if err != nil && !unusable {
		return err //nolint:wrapcheck // the error of the sessions
	}
	// Its first message says where it works, which its site tells once it is prepared.
	if err := s.sessions.WaitPlaced(ctx, opened.GetId()); err != nil {
		return err //nolint:wrapcheck // the error of the sessions
	}
	return s.engine.change(ctx, userID, func(w *work) error {
		sc, err := w.under(e.TaskID)
		if err != nil || sc == nil {
			return err
		}
		p := sc.exec.Part(taskID)
		if p == nil || p.SessionID != "" {
			return nil
		}
		if unusable {
			p.State, p.Told = taskrun.PartHeld, taskrun.FactHeld
			if err := sc.set(sc.tree.Task(taskID), todo); err != nil {
				return err
			}
			news, err := sc.advance()
			if err != nil {
				return err
			}
			return sc.tell(joined(sc.name(taskID)+" could not start: no agent can work in "+dir+". It is to do again.", news))
		}
		p.SessionID = opened.GetId()
		if err := sc.save(sc.exec); err != nil {
			return err
		}
		if p.State != taskrun.PartStarted {
			// The user put it back to do meanwhile: its agent does not start.
			return nil
		}
		sess, err := sc.tx.Sessions().Get(sc.ctx, userID, p.SessionID)
		if errors.Is(err, session.ErrNotFound) {
			// The user deleted it meanwhile, which what follows sees.
			return nil
		}
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		earlier, err := sc.leftBy(taskID)
		if err != nil {
			return err
		}
		return sc.send("", serviceName, p.SessionID, sc.order(p, sess, earlier))
	})
}

// leftBy returns the branch an agent of an earlier execution left a sub-task on, before it was
// gathered; empty for none.
func (sc *scene) leftBy(taskID string) (string, error) {
	held, err := sc.tx.Executions().OfTask(sc.ctx, sc.userID, sc.it.GetId())
	if err != nil {
		return "", err //nolint:wrapcheck // the error of the repository
	}
	for _, e := range held {
		p := e.Part(taskID)
		if e.ID == sc.exec.ID || p == nil || p.SessionID == "" || p.SessionID == e.SessionID {
			continue
		}
		if p.State == taskrun.PartMerged {
			return "", nil
		}
		sess, err := sc.tx.Sessions().Get(sc.ctx, sc.userID, p.SessionID)
		if errors.Is(err, session.ErrNotFound) {
			continue
		}
		return sess.GetWorksite().GetBranch(), err //nolint:wrapcheck // the error of the repository
	}
	return "", nil
}

// openReviewer opens the session that reviews a pull request, with the settings of the driver, and
// keeps its first message. One whose folder no agent can work in is still to be reviewed.
func (s *service) openReviewer(ctx context.Context, userID string, e *taskrun.Execution, url string) error {
	it, err := s.shown(ctx, userID, e.TaskID)
	if err != nil {
		return err
	}
	repository := e.Review(url).Repository
	at := max(0, slices.IndexFunc(e.Sites, func(site taskrun.Site) bool { return of(site, repository) }))
	if len(e.Sites) == 0 {
		return taskrun.ErrNoFolder
	}
	dir := e.Sites[at].Folder
	opened, err := s.sessions.OpenForTask(ctx, userID, sessionservice.TaskSession{
		CommandID: e.ID + " " + url, TaskID: e.TaskID, Role: reviewer, Title: it.GetTitle(), Cwd: dir, From: e.SessionID,
	})
	unusable := errors.Is(err, sessionservice.ErrInvalidArgument)
	if err != nil && !unusable {
		return err //nolint:wrapcheck // the error of the sessions
	}
	return s.engine.change(ctx, userID, func(w *work) error {
		sc, err := w.under(e.TaskID)
		if err != nil || sc == nil {
			return err
		}
		r := sc.exec.Review(url)
		if r == nil || r.SessionID != "" || r.State != taskrun.ReviewAsked {
			return nil
		}
		if unusable {
			r.State = taskrun.ReviewNone
			news, err := sc.advance()
			if err != nil {
				return err
			}
			return sc.tell(joined(url+" could not be read: no agent can work in "+dir+". It is still to be reviewed.", news))
		}
		r.SessionID = opened.GetId()
		if err := sc.save(sc.exec); err != nil {
			return err
		}
		where := ""
		if e.Sites[at].Shared() {
			where = "You are in the folder of the user, which may be on another branch than the pull request: leave it as it is."
		}
		return sc.send("", serviceName, r.SessionID, joined(fmt.Sprintf("Review the pull request %s, made for %s.", url, quoted(sc.it)), where))
	})
}

// of tells whether a repository, as owner/name, is that of a site.
func of(site taskrun.Site, repository string) bool {
	return repository != "" && (site.Worksite.Repository == repository || len(site.Project) > len(repository) &&
		site.Project[len(site.Project)-len(repository)-1:] == "/"+repository)
}

// deliver gives the agent of a session the messages it was not given yet, in their order, starting it
// when it does not run. Those of a session that is gone are given to nobody.
func (s *service) deliver(ctx context.Context, userID, sessionID string) error {
	for {
		var next *taskrun.Message
		if err := s.engine.read(ctx, userID, func(w *work) error {
			waiting, err := w.tx.Executions().Undelivered(w.ctx, userID)
			for _, m := range waiting {
				if next == nil && m.To == sessionID && !m.Waits {
					next = &m
				}
			}
			return err //nolint:wrapcheck // the error of the repository
		}); err != nil || next == nil {
			return err
		}
		err := s.sessions.Tell(ctx, userID, sessionID, &hubloov1.UserMessage{
			ClientMessageId: next.ID, Text: next.Text, Sender: &hubloov1.MessageSender{SessionId: next.From, Name: next.FromName},
		})
		if err != nil && !errors.Is(err, session.ErrNotFound) {
			return err //nolint:wrapcheck // the error of the sessions
		}
		next.Delivered = true
		if err := s.engine.change(context.WithoutCancel(ctx), userID, func(w *work) error {
			return w.tx.Executions().SaveMessage(w.ctx, userID, *next) //nolint:wrapcheck // the error of the repository
		}); err != nil {
			return err
		}
	}
}

// release lets the messages that waited for the user to write to a session go.
func (s *service) release(ctx context.Context, userID, sessionID string) error {
	var waiting []taskrun.Message
	if err := s.engine.read(ctx, userID, func(w *work) error {
		undelivered, err := w.tx.Executions().Undelivered(w.ctx, userID)
		for _, m := range undelivered {
			if m.Waits && m.To == sessionID {
				waiting = append(waiting, m)
			}
		}
		return err //nolint:wrapcheck // the error of the repository
	}); err != nil || len(waiting) == 0 {
		return err
	}
	return s.engine.change(ctx, userID, func(w *work) error {
		for _, m := range waiting {
			m.Waits = false
			if err := w.tx.Executions().SaveMessage(w.ctx, userID, m); err != nil {
				return err //nolint:wrapcheck // the error of the repository
			}
		}
		return nil
	})
}

// archive archives the sessions of the executions of a task that is done together, once all its pull
// requests are merged and when the settings of its session ask for it, and lets the sites of its other
// projects go.
func (s *service) archive(ctx context.Context, userID, taskID string) error {
	var held []*taskrun.Execution
	due := false
	if err := s.engine.read(ctx, userID, func(w *work) error {
		it, err := w.tx.Tasks().Get(w.ctx, userID, taskID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if held, err = w.tx.Executions().OfTask(w.ctx, userID, taskID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		due = len(it.GetPullRequests()) > 0
		for _, pull := range it.GetPullRequests() {
			due = due && slices.ContainsFunc(held, func(e *taskrun.Execution) bool { return merged(e, pull.GetUrl()) })
		}
		if !due {
			return nil
		}
		due = false
		for _, e := range held {
			sess, err := w.tx.Sessions().Get(w.ctx, userID, e.SessionID)
			if errors.Is(err, session.ErrNotFound) {
				continue
			}
			if err != nil {
				return err //nolint:wrapcheck // the error of the repository
			}
			due = due || sess.GetSettings().GetArchiveOnMerge()
		}
		return nil
	}); err != nil || !due {
		return err
	}
	s.do(userID, "archive "+taskID, func(ctx context.Context) error {
		for _, e := range held {
			if e.Archived || e.State != ended {
				continue
			}
			for _, sessionID := range e.Sessions() {
				if err := s.sessions.ArchiveAutomatically(ctx, userID, sessionID); err != nil && !errors.Is(err, session.ErrNotFound) {
					return err //nolint:wrapcheck // the error of the sessions
				}
			}
			for _, site := range e.Sites[min(1, len(e.Sites)):] {
				if site.Shared() {
					continue
				}
				if _, err := s.sites.Release(ctx, site.Worksite, false); err != nil {
					// It holds work, or its provider is away: it stays with it.
					s.log.Info().Str("worksite", site.Worksite.Name).Msg("the site of a task that is over stays")
				}
			}
			e.Archived = true
			if err := s.engine.change(ctx, userID, func(w *work) error { return w.save(e) }); err != nil {
				return err
			}
		}
		return nil
	})
	return nil
}
