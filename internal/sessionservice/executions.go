package sessionservice

import (
	"context"
	"errors"
	"fmt"
	"slices"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/worksite"
)

// TaskFolders gives the sessions of the tasks the folders their agents work in, which the executions of
// the tasks prepare.
type TaskFolders interface {
	// Place returns the site of a session of a task whose agent never started, asked for by req, and
	// whether its task has one for it: the session is given the site of any other otherwise.
	Place(ctx context.Context, userID string, sess *hubloov1.Session, req worksite.Request) (worksite.Placed, bool, error)
	// Additional returns the folders the agent of a session of a task has besides its own, none for most.
	Additional(ctx context.Context, userID string, sess *hubloov1.Session) (OtherFolders, error)
}

// OtherFolders are the absolute paths of the folders an agent has besides its own.
type OtherFolders struct {
	// Works are those it works in, such as the sites of the other projects of an execution.
	Works []string
	// Reads are those it reads and changes nothing in: the folders of the user themselves.
	Reads []string
}

// beyond tells whether o holds a folder an agent that has had was not given.
func (o OtherFolders) beyond(had OtherFolders) bool {
	added := func(now, before []string) bool {
		return slices.ContainsFunc(now, func(dir string) bool { return !slices.Contains(before, dir) })
	}
	return added(o.Works, had.Works) || added(o.Reads, had.Reads)
}

// TaskSession is a session the service opens for a task, rather than the user.
type TaskSession struct {
	// CommandID names the command: given again, it answers the session opened the first time, unless
	// that one was deleted since.
	CommandID string
	// TaskID is the task it is a chat of, and Role what it does for it.
	TaskID string
	Role   hubloov1.TaskRole
	// Title is its title.
	Title string
	// Cwd is the folder it is listed under.
	Cwd string
	// Settings are those the app sent, taken as Create takes them.
	Settings *hubloov1.SessionSettings
	// From is the session it takes the kind and the settings of, instead of Settings; empty for none.
	From string
}

func (s *service) OpenForTask(ctx context.Context, userID string, o TaskSession) (*hubloov1.Session, error) {
	if err := validateCwd(o.Cwd); err != nil {
		return nil, err
	}
	kind, settings, err := s.settingsFor(ctx, userID, o)
	if err != nil {
		return nil, err
	}
	exec, err := s.executors.Get(kind)
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrInvalidArgument, err)
	}
	// As for a session of the user, the session of the agent is named before anything writes it.
	agentSessionID, err := exec.NewSessionID()
	if err != nil {
		return nil, fmt.Errorf("name the session of the agent: %w", err)
	}
	m, err := s.machines.Get(ctx)
	if err != nil {
		return nil, fmt.Errorf("read the machine: %w", err)
	}
	opened := &hubloov1.Session{
		MachineId: m.GetId(), Kind: kind, Cwd: session.ResolveFolder(o.Cwd), Title: o.Title,
		State:    hubloov1.SessionState_SESSION_STATE_STARTING,
		Settings: settings, TaskId: o.TaskID, TaskRole: o.Role,
	}
	record := func(w *work) error {
		if err := w.tx.Sessions().Create(w.ctx, userID, opened); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if err := w.once("", o.CommandID, opened.GetId()); err != nil {
			return err
		}
		if err := checkFolder(opened.GetCwd()); err != nil {
			return err
		}
		if err := w.claim(opened.GetId(), agentSessionID, false); err != nil {
			return err
		}
		if _, err := w.session(opened); err != nil {
			return err
		}
		return s.linked(w, o.TaskID)
	}
	err = s.journal.run(ctx, userID, record)
	var r replayedError
	if errors.As(err, &r) {
		found, getErr := s.Get(ctx, userID, r.result)
		if !errors.Is(getErr, session.ErrNotFound) {
			return found, getErr
		}
		// The user deleted the session opened the first time: the command opens another.
		err = s.journal.run(ctx, userID, func(w *work) error {
			if err := w.tx.Commands().Forget(w.ctx, userID, "", o.CommandID); err != nil {
				return err //nolint:wrapcheck // the error of the command log
			}
			return record(w)
		})
	}
	if err != nil {
		return nil, fmt.Errorf("open the session of a task: %w", err)
	}
	s.prepareBehind(userID, opened.GetId())
	return s.Get(ctx, userID, opened.GetId())
}

// settingsFor returns the kind and the settings of a session to open for a task: those of the session
// it is opened from, else the settings of the app, refused as Create refuses them.
func (s *service) settingsFor(ctx context.Context, userID string, o TaskSession) (string, *hubloov1.SessionSettings, error) {
	if o.From != "" {
		source, err := s.sessions.Get(ctx, userID, o.From)
		if err != nil {
			return "", nil, err //nolint:wrapcheck // the error of the repository
		}
		return source.GetKind(), proto.CloneOf(source.GetSettings()), nil
	}
	settings, err := s.openSecrets(ctx, o.Settings)
	if err != nil {
		return "", nil, err
	}
	return DefaultKind, settings, validate(settings)
}

// prepareBehind gives a session opened for a task its site behind the answer that opened it, without
// starting its agent, which its first message does.
func (s *service) prepareBehind(userID, sessionID string) {
	unlock := s.starting.lock(sessionID)
	prep := s.beginPreparing(sessionID)
	prepare := func() {
		defer unlock()
		s.prepare(prep, userID, sessionID)
	}
	s.mu.Lock()
	closing := s.closing
	if !closing {
		s.behind.Go(prepare)
	}
	s.mu.Unlock()
	if closing {
		// Nothing is prepared once the service stops, which the site finds at once.
		prepare()
	}
}

func (s *service) WaitPlaced(ctx context.Context, sessionID string) error {
	if err := s.waitPrepared(ctx, sessionID); err != nil {
		return err
	}
	// A session a restart found without its site is given it as it recovers.
	s.mu.Lock()
	r := s.recoveries[sessionID]
	s.mu.Unlock()
	if r == nil {
		return nil
	}
	return s.recovered(ctx, r.userID, sessionID)
}

func (s *service) Tell(ctx context.Context, userID, sessionID string, m *hubloov1.UserMessage) error {
	if err := checkText(m.GetText()); err != nil {
		return err
	}
	if err := s.waitPrepared(ctx, sessionID); err != nil {
		return err
	}
	return s.acted(ctx, userID, sessionID, m.GetClientMessageId(), func() error {
		return s.deliver(ctx, userID, sessionID, m, nil, nil, false)
	})
}

func (s *service) ArchiveAutomatically(ctx context.Context, userID, sessionID string) error {
	return s.archive(ctx, userID, &hubloov1.ArchiveSessionRequest{SessionId: sessionID}, true)
}

// executes tells whether a session is one of an execution of a task, which archives its sessions
// together: the pull request of a branch says nothing of the others.
func executes(sess *hubloov1.Session) bool {
	switch sess.GetTaskRole() {
	case hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR, hubloov1.TaskRole_TASK_ROLE_WORKER, hubloov1.TaskRole_TASK_ROLE_REVIEWER:
		return true
	case hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED, hubloov1.TaskRole_TASK_ROLE_CHAT, hubloov1.TaskRole_TASK_ROLE_PANEL:
	}
	return false
}

// openSite returns the site of a session whose agent never started: the one its task has for it, else
// the one of the providers.
func (s *service) openSite(ctx context.Context, userID string, sess *hubloov1.Session, req worksite.Request) (worksite.Placed, error) {
	if sess.GetTaskId() != "" {
		placed, ours, err := s.taskFolders.Place(ctx, userID, sess, req)
		if err != nil || ours {
			return placed, err //nolint:wrapcheck // the error of the task, which says what failed
		}
	}
	return s.sites.Open(ctx, req) //nolint:wrapcheck // wrapped by the caller
}

// additional returns the folders the agent of a session has besides its own. Without them, the agent asks
// before it touches them.
func (s *service) additional(ctx context.Context, userID string, sess *hubloov1.Session) OtherFolders {
	if sess.GetTaskId() == "" {
		return OtherFolders{}
	}
	others, err := s.taskFolders.Additional(ctx, userID, sess)
	if err != nil {
		s.log.Warn().Err(err).Str("session_id", sess.GetId()).Msg("find the other folders of a session of a task")
	}
	return others
}

// shared tells whether another session of the user, not archived, holds the worksite of a session: the
// sessions of an execution that work on the branch of the task work in one, and the one that drives it
// works in that of each project.
func (s *service) shared(ctx context.Context, userID string, sess *hubloov1.Session) bool {
	held := sess.GetWorksite()
	if held.GetProvider() == "" {
		return false
	}
	sessions, err := s.sessions.List(ctx, userID, false)
	if err != nil {
		// Letting go a worksite another agent works in is worse than leaving one behind.
		s.log.Warn().Err(err).Str("session_id", sess.GetId()).Msg("look for the other sessions of a worksite")
		return true
	}
	for _, other := range sessions {
		w := other.GetWorksite()
		if other.GetId() != sess.GetId() && w.GetProvider() == held.GetProvider() && w.GetName() == held.GetName() && !w.GetReleased() {
			return true
		}
		if sess.GetTaskId() != "" && other.GetTaskId() == sess.GetTaskId() && other.GetTaskRole() == hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR &&
			slices.Contains(s.additional(ctx, userID, other).Works, held.GetDir()) {
			return true
		}
	}
	return false
}
