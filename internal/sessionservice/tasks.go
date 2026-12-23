package sessionservice

import (
	"context"
	"errors"
	"fmt"
	"regexp"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/tasktext"
)

// serviceName signs the messages of the service.
const serviceName = "Hubloo"

// languageTag matches a language as an app names it, a BCP 47 tag such as fr or pt-BR: it goes into
// what the agent reads, so nothing else does.
var languageTag = regexp.MustCompile(`^[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8}){0,4}$`)

// Tasks is what the sessions ask of the tasks they are chats of, which they know by their identifiers
// alone. Each call belongs to the unit of work of tx, and returns the events it journaled there.
type Tasks interface {
	// Title returns the title of a task. It fails as Linked does.
	Title(ctx context.Context, tx store.Tx, userID, taskID string) (string, error)
	// Linked tells that a session became a chat of a task, or was one and is gone. It fails, with the
	// error of the tasks, for a task that does not exist for the user.
	Linked(ctx context.Context, tx store.Tx, userID, taskID string) ([]*hubloov1.Event, error)
	// Answered tells that the user wrote in the session sessionID, a chat of a task, which waited for
	// it when it is blocked.
	Answered(ctx context.Context, tx store.Tx, userID, sessionID, taskID string) ([]*hubloov1.Event, error)
}

// taskLink returns the task a new session is a chat of and what it does for it, as the app asks: only
// the service itself makes the sessions of an execution.
func taskLink(req *hubloov1.CreateSessionRequest) (string, hubloov1.TaskRole, error) {
	taskID, role := req.GetTaskId(), req.GetTaskRole()
	switch {
	case taskID == "" && role == hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED:
		return "", role, nil
	case taskID == "":
		return "", role, fmt.Errorf("%w: a session of no task has no role", ErrInvalidArgument)
	case role == hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED:
		return taskID, hubloov1.TaskRole_TASK_ROLE_CHAT, nil
	case role != hubloov1.TaskRole_TASK_ROLE_CHAT && role != hubloov1.TaskRole_TASK_ROLE_PANEL:
		return "", role, fmt.Errorf("%w: only the service gives this role", ErrInvalidArgument)
	}
	return taskID, role, nil
}

// firstOf returns the first message of a new session of role as req asks for it: the one of the user,
// its images shown by previews, or the one of the service for an agent that starts before the user said
// anything, which startOn writes once the task is known; nil for none.
func firstOf(
	req *hubloov1.CreateSessionRequest, role hubloov1.TaskRole, previews []*hubloov1.ImagePreview,
) (*hubloov1.UserMessage, error) {
	said := req.GetText() != "" || len(previews) > 0
	if req.GetTaskStart() == hubloov1.TaskStart_TASK_START_UNSPECIFIED {
		if !said {
			return nil, nil //nolint:nilnil // a session without a first message is no error
		}
		return &hubloov1.UserMessage{ClientMessageId: req.GetClientMessageId(), Text: req.GetText(), Images: previews}, nil
	}
	switch {
	case role != hubloov1.TaskRole_TASK_ROLE_CHAT:
		return nil, fmt.Errorf("%w: only a chat of a task starts without a word of the user", ErrInvalidArgument)
	case req.GetTaskStart() != hubloov1.TaskStart_TASK_START_INTENTION:
		return nil, fmt.Errorf("%w: unknown start of a chat of a task", ErrInvalidArgument)
	case said:
		return nil, fmt.Errorf("%w: a chat that starts without a word of the user has no message", ErrInvalidArgument)
	case req.GetLanguage() != "" && !languageTag.MatchString(req.GetLanguage()):
		return nil, fmt.Errorf("%w: malformed language", ErrInvalidArgument)
	}
	return &hubloov1.UserMessage{
		ClientMessageId: req.GetClientMessageId(), Sender: &hubloov1.MessageSender{Name: serviceName},
	}, nil
}

// startOn writes in first, the message of the service that starts the agent of a chat, what req asks of
// that agent, in the unit of work that creates the session; it leaves the message of the user as it is.
func (s *service) startOn(w *work, first *hubloov1.UserMessage, req *hubloov1.CreateSessionRequest) error {
	if req.GetTaskStart() == hubloov1.TaskStart_TASK_START_UNSPECIFIED {
		return nil
	}
	title, err := s.tasks.Title(w.ctx, w.tx, w.userID, req.GetTaskId())
	if err != nil {
		return err //nolint:wrapcheck // the error of the tasks, which the app is told
	}
	first.Text = tasktext.Start(req.GetTaskStart(), tasktext.Name(title, req.GetTaskId()), req.GetLanguage())
	return nil
}

// inFolder returns the settings of the small chat of a task, whose agent works in the folder itself: it
// changes the task and touches no code, so no worksite is prepared for it, and the merge of a pull
// request of the branch the user has there says nothing of it.
func inFolder(settings *hubloov1.SessionSettings) *hubloov1.SessionSettings {
	if settings = proto.CloneOf(settings); settings == nil {
		settings = &hubloov1.SessionSettings{}
	}
	settings.Worksite, settings.ArchiveOnMerge = proto.String(""), false
	return settings
}

// linked tells the tasks that a session of taskID came or went; an empty one is of no task.
func (s *service) linked(w *work, taskID string) error {
	if taskID == "" {
		return nil
	}
	events, err := s.tasks.Linked(w.ctx, w.tx, w.userID, taskID)
	w.events = append(w.events, events...)
	return err //nolint:wrapcheck // the error of the tasks, which the app is told
}

// inherit makes the copy of a session a chat of the task its source is one of now. A copy of a session
// of an execution is a chat as the user opens one: an execution makes its own sessions.
func (w *work) inherit(source, copied *hubloov1.Session) error {
	current, err := w.get(source.GetId())
	if err != nil {
		return err
	}
	copied.TaskId, copied.TaskRole, copied.TaskStart = current.GetTaskId(), current.GetTaskRole(), current.GetTaskStart()
	if copied.GetTaskId() != "" && copied.GetTaskRole() != hubloov1.TaskRole_TASK_ROLE_PANEL {
		copied.TaskRole = hubloov1.TaskRole_TASK_ROLE_CHAT
	}
	return nil
}

// answered tells the task of a session that the user wrote in its chat. The small chat beside a task
// and the one that reviews a pull request ask nothing the task waits for. A failure is logged: the
// message goes on.
func (s *service) answered(ctx context.Context, userID, sessionID string) {
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err == nil {
		switch sess.GetTaskRole() {
		case hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED, hubloov1.TaskRole_TASK_ROLE_PANEL, hubloov1.TaskRole_TASK_ROLE_REVIEWER:
			return
		case hubloov1.TaskRole_TASK_ROLE_CHAT, hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR, hubloov1.TaskRole_TASK_ROLE_WORKER:
		}
		err = s.journal.run(ctx, userID, func(w *work) error {
			// The task may have been deleted meanwhile, and the session have left it.
			current, err := w.get(sessionID)
			if err != nil || current.GetTaskId() == "" {
				return err
			}
			events, err := s.tasks.Answered(w.ctx, w.tx, userID, sessionID, current.GetTaskId())
			w.events = append(w.events, events...)
			return err //nolint:wrapcheck // logged below
		})
	}
	if err != nil {
		s.log.Warn().Err(err).Str("session_id", sessionID).Msg("tell the task that the user answered in its chat")
	}
}

// Unlink keeps the time each session that stays last changed: the user did nothing in it.
func (s *service) Unlink(
	ctx context.Context, tx store.Tx, userID string, taskIDs []string,
) (sessionIDs []string, events []*hubloov1.Event, err error) {
	chats, err := tx.Sessions().OfTasks(ctx, userID, taskIDs)
	if err != nil {
		return nil, nil, err //nolint:wrapcheck // the error of the repository
	}
	w := &work{ctx: ctx, tx: tx, userID: userID}
	for _, chat := range chats {
		sessionIDs = append(sessionIDs, chat.ID)
		if chat.Role == hubloov1.TaskRole_TASK_ROLE_PANEL {
			if _, err := w.delete(chat.ID); err != nil {
				return nil, nil, err
			}
			continue
		}
		sess, err := w.get(chat.ID)
		if err != nil {
			return nil, nil, err
		}
		sess.TaskId, sess.TaskRole = "", hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED
		sess.TaskStart = hubloov1.TaskStart_TASK_START_UNSPECIFIED
		if err := tx.Sessions().UpdateAt(ctx, userID, sess, sess.GetUpdateTime().AsTime()); err != nil {
			return nil, nil, err //nolint:wrapcheck // the error of the repository
		}
		if _, err := w.session(sess); err != nil {
			return nil, nil, err
		}
	}
	return sessionIDs, w.events, nil
}

func (s *service) StopBehind(userID string, sessionIDs []string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return
	}
	for _, sessionID := range sessionIDs {
		s.behind.Go(func() {
			ctx, cancel := context.WithTimeout(s.backgroundCtx, startTimeout)
			defer cancel()
			err := s.Stop(ctx, userID, &hubloov1.StopSessionRequest{SessionId: sessionID})
			if errors.Is(err, session.ErrNotFound) {
				err = s.letGo(ctx, sessionID)
			}
			if err != nil {
				s.log.Warn().Err(err).Str("session_id", sessionID).Msg("stop the agent of a session whose task was deleted")
			}
		})
	}
}

// letGo stops the agent of a session already deleted, what it still says dropped, and forgets the
// session, as Delete does for the one it deletes. A small chat has no worksite to release.
func (s *service) letGo(ctx context.Context, sessionID string) error {
	// An agent about to start holds the lock of the session: it is stopped once it has.
	unlock := s.starting.lock(sessionID)
	lr := s.drop(sessionID)
	unlock()
	s.inspector.Unfollow(sessionID)
	s.cancelCards(sessionID)
	if lr != nil {
		if err := s.halt(ctx, lr); err != nil {
			return err
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.stopped, sessionID)
	delete(s.resumes, sessionID)
	delete(s.placed, sessionID)
	return nil
}
