package taskrunservice

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/rs/zerolog"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskservice"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/internal/worksite"
)

type service struct {
	engine   *Engine
	tasks    taskservice.TaskService
	sessions sessionservice.SessionService
	insp     inspector.Inspector
	sites    worksite.Sites
	users    user.UserRepository
	log      zerolog.Logger
	*follower
}

// New returns the TaskRunService of the executions engine changes. Their sessions are those of
// sessions, whose pull requests insp sees merge, and sites let the sites of their projects go.
func New(
	engine *Engine, tasks taskservice.TaskService, sessions sessionservice.SessionService, insp inspector.Inspector,
	sites worksite.Sites, users user.UserRepository, log zerolog.Logger,
) TaskRunService {
	s := &service{
		engine: engine, tasks: tasks, sessions: sessions, insp: insp, sites: sites, users: users,
		log: log.With().Str("component", "taskrun").Logger(),
	}
	s.follower = newFollower(engine.bus, s.log)
	s.catchUp, s.wrote = s.bringUp, s.release
	engine.ring, engine.behind = s.kick, insp.WorksBehind
	engine.halt = func(userID string, left *departure) {
		s.watch(userID)
		s.do(userID, "halt "+left.it.GetId(), func(ctx context.Context) error {
			s.interrupt(ctx, userID, left)
			return nil
		})
	}
	insp.OnMerged(s.merged)
	return s
}

// commandScope stands for the session in the log of the commands, whose identifiers it never is.
const commandScope = "executions"

func (s *service) Start(ctx context.Context, userID string, req *hubloov1.StartExecutionRequest) (*hubloov1.Task, error) {
	if req.GetMode() != inChat && req.GetMode() != withAgents {
		return nil, fmt.Errorf("%w: the mode of the execution is unknown", taskservice.ErrInvalidArgument)
	}
	s.watch(userID)
	if err := s.seeMerged(ctx, userID, req.GetTaskId()); err != nil {
		return nil, err
	}
	s.engine.mu.Lock()
	defer s.engine.mu.Unlock()
	l := &launch{mode: req.GetMode(), commandID: req.GetCommandId()}
	err := s.engine.changeLocked(ctx, userID, func(w *work) error { return l.record(w, req.GetTaskId()) })
	if err != nil {
		return nil, err
	}
	if l.repeated {
		return s.shown(ctx, userID, req.GetTaskId())
	}
	title := orchestratorName
	if req.GetMode() == inChat {
		title = l.it.GetTitle()
	}
	opened, err := s.sessions.OpenForTask(ctx, userID, sessionservice.TaskSession{
		CommandID: l.exec.ID, TaskID: l.it.GetId(), Role: orchestrator, Title: title, Cwd: l.folder, Settings: req.GetSettings(),
	})
	if err != nil {
		if undo := s.engine.changeLocked(context.WithoutCancel(ctx), userID, l.undo); undo != nil {
			s.log.Error().Err(undo).Msg("undo an execution whose session cannot be opened")
		}
		return nil, err //nolint:wrapcheck // the error of the sessions, which the app is told
	}
	err = s.engine.changeLocked(context.WithoutCancel(ctx), userID, func(w *work) error {
		e, err := w.open(l.it.GetId())
		if err != nil || e == nil {
			return err
		}
		e.SessionID = opened.GetId()
		if err := w.save(e); err != nil {
			return err
		}
		return w.changed(l.it)
	})
	if err != nil {
		return nil, err
	}
	return s.shown(ctx, userID, req.GetTaskId())
}

// launch is an execution being launched.
type launch struct {
	mode      hubloov1.TaskExecutionMode
	commandID string
	// repeated tells that the command was given before.
	repeated bool
	it       *hubloov1.Task
	// before is the status of the task before the launch.
	before hubloov1.TaskStatus
	exec   *taskrun.Execution
	// folder is the one its driver works in.
	folder string
}

// record keeps a new execution of a task, once for the command, and sets the task running.
func (l *launch) record(w *work, taskID string) error {
	tree, it, err := w.tree(taskID)
	if err != nil {
		return err
	}
	if l.commandID != "" {
		fresh, _, err := w.tx.Commands().Record(w.ctx, w.userID, commandScope, l.commandID, taskID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the command log
		}
		if l.repeated = !fresh; l.repeated {
			return nil
		}
	}
	held, err := w.tx.Executions().OfTask(w.ctx, w.userID, taskID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if len(held) > 0 && held[0].State != ended {
		return taskrun.ErrRunning
	}
	subtasks := tree.Subtasks(taskID)
	e := &taskrun.Execution{TaskID: taskID, Mode: l.mode}
	e.TakeIn(subtasks)
	if slices.ContainsFunc(subtasks, func(sub *hubloov1.Task) bool { return len(tree.Subtasks(sub.GetId())) > 0 }) ||
		!slices.ContainsFunc(e.Parts, func(p *taskrun.Part) bool { return e.CanStart(tree, p.TaskID) }) {
		return taskrun.ErrNothingToExecute
	}
	projects := taskrun.Folders(it, subtasks)
	if len(projects) == 0 {
		return taskrun.ErrNoFolder
	}
	// What an execution before knows of the pull requests holds until work is merged into them.
	for _, pull := range it.GetPullRequests() {
		r := &taskrun.Review{URL: pull.GetUrl(), Repository: pull.GetRepository()}
		if len(held) > 0 {
			if known := held[0].Review(r.URL); known != nil {
				r.Merged = known.Merged
				if known.State == taskrun.ReviewApproved {
					r.State = known.State
				}
			}
		}
		e.Reviews = append(e.Reviews, r)
	}
	if err := w.tx.Executions().Create(w.ctx, w.userID, e); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	l.it, l.before, l.exec, l.folder = it, it.GetStatus(), e, projects[0].GetPath()
	if err := w.set(it, running); err != nil {
		return err
	}
	return w.follow(it)
}

// undo forgets an execution whose session cannot be opened, so that the user launches it again.
func (l *launch) undo(w *work) error {
	if err := w.tx.Executions().Delete(w.ctx, w.userID, l.exec.ID); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if l.commandID != "" {
		if err := w.tx.Commands().Forget(w.ctx, w.userID, commandScope, l.commandID); err != nil {
			return err //nolint:wrapcheck // the error of the command log
		}
	}
	return w.reset(l.it.GetId(), l.before)
}

// reset gives a task a status again, and has those above it follow.
func (w *work) reset(taskID string, status hubloov1.TaskStatus) error {
	_, it, err := w.tree(taskID)
	if err != nil {
		return err
	}
	if err := w.set(it, status); err != nil {
		return err
	}
	return w.follow(it)
}

// shown returns a task as the app shows it.
func (s *service) shown(ctx context.Context, userID, taskID string) (*hubloov1.Task, error) {
	page, err := s.tasks.GetTask(ctx, userID, taskID)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the tasks
	}
	return page.GetTask(), nil
}

// command runs fn on the execution of a task under way, and returns the task.
func (s *service) command(ctx context.Context, userID, taskID string, fn func(sc *scene) error) (*hubloov1.Task, error) {
	err := s.engine.change(ctx, userID, func(w *work) error {
		if _, err := w.tx.Tasks().Get(w.ctx, userID, taskID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		e, err := w.open(taskID)
		if err != nil {
			return err
		}
		if e == nil {
			return taskrun.ErrNotRunning
		}
		sc, err := w.scene(e)
		if err != nil {
			return err
		}
		return fn(sc)
	})
	if err != nil {
		return nil, err
	}
	return s.shown(ctx, userID, taskID)
}

func (s *service) Pause(ctx context.Context, userID, taskID string) (*hubloov1.Task, error) {
	return s.command(ctx, userID, taskID, func(sc *scene) error {
		sc.exec.State = paused
		news, err := sc.advance()
		if err != nil {
			return err
		}
		return sc.tell(news)
	})
}

func (s *service) ResumeExecution(ctx context.Context, userID, taskID string) (*hubloov1.Task, error) {
	return s.command(ctx, userID, taskID, func(sc *scene) error {
		sc.exec.TakeIn(sc.tree.Subtasks(taskID))
		for _, r := range sc.exec.Reviews {
			if r.State != taskrun.ReviewHeld {
				continue
			}
			if err := sc.review(r); err != nil {
				return err
			}
		}
		news, err := sc.advance()
		if err != nil || news == "" {
			return err
		}
		return sc.tell("The user resumed the execution.\n\n" + news)
	})
}

func (s *service) UpdateTask(ctx context.Context, userID string, req *hubloov1.UpdateTaskRequest) (*hubloov1.Task, error) {
	if req.Status == nil {
		return s.tasks.UpdateTask(ctx, userID, req) //nolint:wrapcheck // the error of the tasks
	}
	left, err := s.engine.leaving(ctx, userID, req.GetTaskId(), func() error {
		_, err := s.tasks.UpdateTask(ctx, userID, req)
		return err //nolint:wrapcheck // the error of the tasks
	})
	if err != nil {
		return nil, err
	}
	if left != nil {
		s.interrupt(context.WithoutCancel(ctx), userID, left)
	}
	return s.shown(ctx, userID, req.GetTaskId())
}

// departure is a task the user took out of running.
type departure struct {
	it *hubloov1.Task
	// at is when they did.
	at time.Time
	// sessions are those whose agents were doing it, or a task under it.
	sessions []string
}

// leaving runs update, which sets the status of a task for the user, and records what follows when the
// task leaves running, whatever its new status: it is returned then, for its agents to be interrupted.
func (g *Engine) leaving(ctx context.Context, userID, taskID string, update func() error) (*departure, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	left := &departure{at: g.now()}
	var before hubloov1.TaskStatus
	launched := false
	if err := g.read(ctx, userID, func(w *work) error {
		it, err := w.tx.Tasks().Get(w.ctx, userID, taskID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		before = it.GetStatus()
		e, err := w.open(taskID)
		launched = e != nil
		return err
	}); err != nil {
		return nil, err
	}
	if err := update(); err != nil {
		return nil, err
	}
	// A task blocked while it is executed has agents at work too.
	if before != running && (before != blocked || !launched) {
		return nil, nil //nolint:nilnil // nothing left running
	}
	// What follows a status that is set follows whatever becomes of the request.
	err := g.changeLocked(context.WithoutCancel(ctx), userID, func(w *work) error {
		tree, it, err := w.tree(taskID)
		if err != nil {
			return err
		}
		if it.GetStatus() == before || it.GetStatus() == running {
			left = nil
			return nil
		}
		left.it = it
		left.sessions, err = w.leave(tree, it)
		return err
	})
	return left, err
}

// leave records that the user took a task out of running: its execution ends, the sub-tasks that ran
// going back to do; as a sub-task, it is held, or blocked until the user answers. It returns the
// sessions whose agents were doing it, or a task under it.
func (w *work) leave(tree *task.Tree, it *hubloov1.Task) ([]string, error) {
	ids := []string{it.GetId()}
	for _, under := range tree.Under(it.GetId()) {
		ids = append(ids, under.GetId())
	}
	linked, err := w.tx.Sessions().OfTasks(w.ctx, w.userID, ids)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	var left []string
	for _, one := range linked {
		// The small chat beside the page does none of the work.
		if one.Role != panel {
			left = append(left, one.ID)
		}
	}
	own, err := w.open(it.GetId())
	if err != nil {
		return nil, err
	}
	if own != nil {
		return append(left, own.Sessions()...), w.stop(own, tree)
	}
	if it.GetParentId() == "" {
		return left, nil
	}
	above, err := w.open(it.GetParentId())
	if err != nil || above == nil || above.Part(it.GetId()) == nil {
		return left, err
	}
	p := above.Part(it.GetId())
	if p.State == taskrun.PartStarted {
		left = append(left, p.SessionID)
		if it.GetStatus() == blocked {
			p.Blocked = taskrun.CauseStopped
		}
	}
	sc, err := w.scene(above)
	if err != nil {
		return nil, err
	}
	news, err := sc.advance()
	if err != nil {
		return nil, err
	}
	return left, sc.tell(news)
}

// stop ends an execution before its end. Its sub-tasks that ran go back to do, and no agent is woken:
// what the driver has to know waits with the messages not given yet for the next one of the user.
func (w *work) stop(e *taskrun.Execution, tree *task.Tree) error {
	for _, taskID := range e.Stop() {
		if sub := tree.Task(taskID); sub.GetStatus() == running || sub.GetStatus() == blocked {
			if err := w.set(sub, todo); err != nil {
				return err
			}
		}
	}
	if err := w.save(e); err != nil {
		return err
	}
	if err := w.hold(e.TaskID); err != nil {
		return err
	}
	if e.SessionID == "" {
		return nil
	}
	return w.tx.Executions().AddMessage(w.ctx, w.userID, &taskrun.Message{ //nolint:wrapcheck // the error of the repository
		TaskID: e.TaskID, FromName: serviceName, To: e.SessionID, Waits: true,
		Text: "The user stopped the execution. The sub-tasks that ran are to do again, and what was not merged stays on its branch. " +
			"Do what the user asks now, and nothing else.",
	})
}

// hold keeps the messages of the execution of a task no agent was given yet until the user writes.
func (w *work) hold(taskID string) error {
	undelivered, err := w.tx.Executions().Undelivered(w.ctx, w.userID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	for _, m := range undelivered {
		if m.TaskID != taskID {
			continue
		}
		m.Waits = true
		if err := w.tx.Executions().SaveMessage(w.ctx, w.userID, m); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
	}
	return nil
}

// interrupt stops what the agents of a task the user took out of running do, and takes back the messages
// of its execution they did not read by then: those wait for the next message of the user. What fails is
// logged, the others go on.
func (s *service) interrupt(ctx context.Context, userID string, left *departure) {
	var sent []taskrun.Message
	if err := s.engine.read(ctx, userID, func(w *work) error {
		for _, taskID := range []string{left.it.GetId(), left.it.GetParentId()} {
			held, err := w.tx.Executions().Messages(w.ctx, userID, taskID)
			if err != nil {
				return err //nolint:wrapcheck // the error of the repository
			}
			sent = append(sent, held...)
		}
		return nil
	}); err != nil {
		s.log.Warn().Err(err).Msg("read the messages of the agents the user stopped")
	}
	for _, sessionID := range slices.Compact(slices.Sorted(slices.Values(left.sessions))) {
		log := s.log.With().Str("session_id", sessionID).Logger()
		for _, m := range sent {
			if m.To == sessionID && m.Delivered && m.CreateTime.Before(left.at) {
				if err := s.takeBack(ctx, userID, m); err != nil {
					log.Warn().Err(err).Msg("take back a message of an agent the user stopped")
				}
			}
		}
		if err := s.halt(ctx, userID, sessionID); err != nil {
			log.Warn().Err(err).Msg("interrupt an agent the user stopped")
		}
	}
}

// takeBack takes a message out of the queue of an agent when it is still there, and keeps it until the
// user writes, as a message of its own: the sessions give each identifier once.
func (s *service) takeBack(ctx context.Context, userID string, m taskrun.Message) error {
	taken, err := s.sessions.Withdraw(ctx, userID, &hubloov1.WithdrawMessageRequest{SessionId: m.To, ClientMessageId: m.ID})
	if err != nil || !taken {
		return err //nolint:wrapcheck // the error of the sessions
	}
	return s.engine.change(ctx, userID, func(w *work) error {
		if err := w.tx.Executions().DropMessage(w.ctx, userID, m.ID); err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		m.Delivered, m.Waits = false, true
		return w.tx.Executions().AddMessage(w.ctx, userID, &m) //nolint:wrapcheck // the error of the repository
	})
}

// halt stops what the agent of a session does; one that did not start yet does not. A session that is
// gone has none.
func (s *service) halt(ctx context.Context, userID, sessionID string) error {
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if errors.Is(err, session.ErrNotFound) {
		return nil
	}
	if err != nil {
		return err //nolint:wrapcheck // the error of the sessions
	}
	if sess.GetState() == hubloov1.SessionState_SESSION_STATE_STARTING {
		return s.sessions.Stop(ctx, userID, &hubloov1.StopSessionRequest{SessionId: sessionID}) //nolint:wrapcheck // the error of the sessions
	}
	return s.sessions.Interrupt(ctx, userID, &hubloov1.InterruptSessionRequest{SessionId: sessionID}) //nolint:wrapcheck // the error of the sessions
}

// worksIn tells whether a session of an execution works in a repository, as far as its site tells.
func worksIn(e *taskrun.Execution, sess *hubloov1.Session, repository string) bool {
	if held := sess.GetWorksite().GetRepository(); held != "" {
		return held == repository
	}
	for _, site := range e.Sites {
		if session.ResolveFolder(site.Folder) == sess.GetCwd() {
			return of(site, repository)
		}
	}
	return true
}

// seeMerged records the pull requests of the latest execution of a task that merged since: the inspector
// tells it of the sessions archived on merge alone.
func (s *service) seeMerged(ctx context.Context, userID, taskID string) error {
	var held []*taskrun.Execution
	err := s.engine.read(ctx, userID, func(w *work) (err error) {
		held, err = w.tx.Executions().OfTask(w.ctx, userID, taskID)
		return err //nolint:wrapcheck // the error of the repository
	})
	if err != nil || len(held) == 0 {
		return err
	}
	for _, sessionID := range held[0].Sessions() {
		if s.insp.PullRequest(sessionID).GetState() == hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED {
			s.merged(userID, sessionID)
		}
	}
	return nil
}

// merged records that the pull request of the branch of a session merged, as the inspector sees it.
func (s *service) merged(userID, sessionID string) {
	pull := s.insp.PullRequest(sessionID)
	err := s.engine.change(s.ctx, userID, func(w *work) error {
		e, err := w.tx.Executions().OfSession(w.ctx, userID, sessionID)
		if errors.Is(err, taskrun.ErrNotFound) {
			return nil
		}
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		sess, err := w.tx.Sessions().Get(w.ctx, userID, sessionID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		for _, r := range e.Reviews {
			shows := pull != nil && strings.HasSuffix(r.URL, fmt.Sprintf("/pull/%d", pull.GetNumber())) && worksIn(e, sess, r.Repository)
			if shows {
				r.Merged = r.Merged || pull.GetState() == hubloov1.PullRequestState_PULL_REQUEST_STATE_MERGED
				continue
			}
			// A session that moved to another branch since shows another: the driver was on the branch of its
			// first project, a reviewer on that of its pull request.
			first := sessionID == e.SessionID && len(e.Sites) > 0 && !e.Sites[0].Shared() && of(e.Sites[0], r.Repository)
			r.Merged = r.Merged || r.SessionID == sessionID || first
		}
		return w.save(e)
	})
	if err != nil {
		s.log.Error().Err(err).Str("session_id", sessionID).Msg("record that a pull request of a task merged")
	}
}
