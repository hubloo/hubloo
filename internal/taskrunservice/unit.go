package taskrunservice

import (
	"context"
	"errors"
	"maps"
	"slices"
	"sync"
	"time"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskrun"
	"github.com/hubloo/hubloo/internal/taskservice"
)

// The statuses, the states and the roles, under shorter names.
const (
	todo    = hubloov1.TaskStatus_TASK_STATUS_TODO
	running = hubloov1.TaskStatus_TASK_STATUS_RUNNING
	blocked = hubloov1.TaskStatus_TASK_STATUS_BLOCKED
	done    = hubloov1.TaskStatus_TASK_STATUS_DONE

	goes   = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_RUNNING
	paused = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_PAUSED
	ended  = hubloov1.TaskExecutionState_TASK_EXECUTION_STATE_ENDED

	inChat     = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_CHAT
	withAgents = hubloov1.TaskExecutionMode_TASK_EXECUTION_MODE_AGENTS

	chat         = hubloov1.TaskRole_TASK_ROLE_CHAT
	panel        = hubloov1.TaskRole_TASK_ROLE_PANEL
	orchestrator = hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR
	worker       = hubloov1.TaskRole_TASK_ROLE_WORKER
	reviewer     = hubloov1.TaskRole_TASK_ROLE_REVIEWER
)

// Engine changes the executions in units of work, for the commands of the user, for the tools of the
// agents and as their sessions change.
type Engine struct {
	store store.Store
	bus   bus.Bus
	now   func() time.Time
	// mu orders the changes: a status the user sets and the end it puts to an execution are one change
	// for the others.
	mu sync.Mutex
	// ring tells that something of a user changed, for what has to follow outside the units of work,
	// and halt that the agents of a task have to be interrupted.
	ring func(userID string)
	halt func(userID string, left *departure)
	// behind tells whether the agent of a session has work under way in the background.
	behind func(sessionID string) bool
}

// NewEngine returns the Engine of the executions kept in st, which announces their changes on b.
func NewEngine(st store.Store, b bus.Bus) *Engine {
	return &Engine{
		store: st, bus: b, now: time.Now,
		ring: func(string) {}, halt: func(string, *departure) {}, behind: func(string) bool { return false },
	}
}

// work is a unit of work of a user, and the events it journals.
type work struct {
	ctx    context.Context //nolint:containedctx // the context of the unit of work, which fn is given
	tx     store.Tx
	userID string
	now    time.Time
	behind func(sessionID string) bool
	events []*hubloov1.Event
	// left is what the unit of work took out of running, whose agents are interrupted once it is kept.
	left *departure
}

// change runs fn in a unit of work of userID, then publishes the events it journaled.
func (g *Engine) change(ctx context.Context, userID string, fn func(w *work) error) error {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.changeLocked(ctx, userID, fn)
}

// changeLocked is change for a caller that holds mu.
func (g *Engine) changeLocked(ctx context.Context, userID string, fn func(w *work) error) error {
	var events []*hubloov1.Event
	var left *departure
	err := g.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		w := &work{ctx: ctx, tx: tx, userID: userID, now: g.now(), behind: g.behind}
		if err := fn(w); err != nil {
			return err
		}
		events, left = w.events, w.left
		return nil
	})
	if err != nil {
		return err //nolint:wrapcheck // the error of fn, or of the store, which says what failed
	}
	for _, e := range events {
		g.bus.Publish(userID, &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: e}})
	}
	if left != nil {
		g.halt(userID, left)
	}
	g.ring(userID)
	return nil
}

// read runs fn in a unit of work of userID that only reads.
func (g *Engine) read(ctx context.Context, userID string, fn func(w *work) error) error {
	return g.store.Read(ctx, func(ctx context.Context, tx store.Tx) error { //nolint:wrapcheck // the error of fn, or of the store
		return fn(&work{ctx: ctx, tx: tx, userID: userID, now: g.now(), behind: g.behind})
	})
}

// changed journals that a task changed.
func (w *work) changed(it *hubloov1.Task) error {
	e := &hubloov1.Event{Change: &hubloov1.Event_TaskChanged{TaskChanged: &hubloov1.TaskChanged{SpaceId: it.GetSpaceId(), TaskId: it.GetId()}}}
	if _, err := w.tx.Events().Append(w.ctx, w.userID, e); err != nil {
		return err //nolint:wrapcheck // the error of the event log
	}
	w.events = append(w.events, e)
	return nil
}

// tree reads the tasks of the space of a task, with that task.
func (w *work) tree(taskID string) (*task.Tree, *hubloov1.Task, error) {
	it, err := w.tx.Tasks().Get(w.ctx, w.userID, taskID)
	if err != nil {
		return nil, nil, err //nolint:wrapcheck // the error of the repository
	}
	listed, err := w.tx.Tasks().List(w.ctx, w.userID, it.GetSpaceId())
	if err != nil {
		return nil, nil, err //nolint:wrapcheck // the error of the repository
	}
	tree := task.NewTree(listed)
	return tree, tree.Task(taskID), nil
}

// set gives a task of a tree a status, and journals it.
func (w *work) set(it *hubloov1.Task, status hubloov1.TaskStatus) error {
	if it.GetStatus() == status {
		return nil
	}
	it.Status = status
	return w.keep(it)
}

// block blocks a task of a tree for a reason, and journals it.
func (w *work) block(it *hubloov1.Task, reason string) error {
	it.Status, it.BlockedReason = blocked, reason
	return w.keep(it)
}

// keep writes a task of a tree as it was changed, and journals it.
func (w *work) keep(it *hubloov1.Task) error {
	if _, err := w.tx.Tasks().Update(w.ctx, w.userID, it); err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	return w.changed(it)
}

// follow has the tasks above a task take the statuses their sub-tasks call for.
func (w *work) follow(it *hubloov1.Task) error {
	events, err := taskservice.Follow(w.ctx, w.tx, w.userID, it.GetParentId())
	w.events = append(w.events, events...)
	return err //nolint:wrapcheck // the error of the tasks, which says what failed
}

// open returns the execution of a task under way, or nil.
func (w *work) open(taskID string) (*taskrun.Execution, error) {
	held, err := w.tx.Executions().OfTask(w.ctx, w.userID, taskID)
	if err != nil || len(held) == 0 || held[0].State == ended {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	return held[0], nil
}

// save keeps an execution.
func (w *work) save(e *taskrun.Execution) error {
	return w.tx.Executions().Save(w.ctx, w.userID, e) //nolint:wrapcheck // the error of the repository
}

// scene is an execution under way with what surrounds it.
type scene struct {
	*work
	exec *taskrun.Execution
	// it is the task of the execution, in tree.
	it   *hubloov1.Task
	tree *task.Tree
	view taskrun.View
	// sessions are those of the execution that are still there.
	sessions map[string]*hubloov1.Session
}

// scene reads what surrounds an execution.
func (w *work) scene(e *taskrun.Execution) (*scene, error) {
	tree, it, err := w.tree(e.TaskID)
	if err != nil {
		return nil, err
	}
	sc := &scene{
		work: w, exec: e, it: it, tree: tree, sessions: map[string]*hubloov1.Session{},
		view: taskrun.View{Tree: tree, Agents: map[string]taskrun.Agent{}, Now: w.now},
	}
	waiting, err := w.tx.Executions().Undelivered(w.ctx, w.userID)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	awaits := map[string]bool{}
	for _, m := range waiting {
		awaits[m.To] = awaits[m.To] || !m.Waits
	}
	for _, sessionID := range e.Sessions() {
		sess, err := w.tx.Sessions().Get(w.ctx, w.userID, sessionID)
		if errors.Is(err, session.ErrNotFound) {
			continue
		}
		if err != nil {
			return nil, err //nolint:wrapcheck // the error of the repository
		}
		cards, err := w.tx.Cards().Waiting(w.ctx, w.userID, sessionID)
		if err != nil {
			return nil, err //nolint:wrapcheck // the error of the repository
		}
		sc.sessions[sessionID] = sess
		sc.view.Agents[sessionID] = taskrun.Agent{
			State: sess.GetState(), Asks: len(sess.GetPendingPermissions()) > 0 || len(cards) > 0,
			Awaits: awaits[sessionID], WorksBehind: w.behind(sessionID), Since: sess.GetUpdateTime().AsTime(),
		}
	}
	sc.view.Chats, err = sc.byHand()
	return sc, err
}

// byHand returns the chats that did a sub-task the user set done on a branch of their own no execution of
// the task gathered yet, by sub-task: one the user opened, or that of an agent of an execution stopped.
func (sc *scene) byHand() (map[string]string, error) {
	var ids []string
	for _, sub := range sc.tree.Subtasks(sc.it.GetId()) {
		if sub.GetStatus() == done && sc.exec.Part(sub.GetId()) == nil {
			ids = append(ids, sub.GetId())
		}
	}
	if len(ids) == 0 {
		return nil, nil
	}
	opened, err := sc.tx.Sessions().OfTasks(sc.ctx, sc.userID, ids)
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	earlier, err := sc.tx.Executions().OfTask(sc.ctx, sc.userID, sc.it.GetId())
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the repository
	}
	chats, told := map[string]string{}, map[string]bool{}
	for _, one := range opened {
		// The latest with a branch tells: the work of those before it was left, or gathered.
		if told[one.TaskID] || one.Role != chat && one.Role != worker {
			continue
		}
		sess, err := sc.tx.Sessions().Get(sc.ctx, sc.userID, one.ID)
		if err != nil {
			return nil, err //nolint:wrapcheck // the error of the repository
		}
		if sess.GetWorksite().GetBranch() == "" {
			continue
		}
		told[one.TaskID] = true
		if !slices.ContainsFunc(earlier, func(e *taskrun.Execution) bool {
			p := e.Part(one.TaskID)
			return p != nil && p.SessionID == one.ID && p.State == taskrun.PartMerged
		}) {
			chats[one.TaskID], sc.sessions[one.ID] = one.ID, sess
		}
	}
	return chats, nil
}

// advance applies what follows from the execution as it stands, keeps it, and returns what its driver
// has to be told, empty when that is nothing.
func (sc *scene) advance() (string, error) {
	if sc.exec.State != ended && sc.exec.SessionID != "" && sc.sessions[sc.exec.SessionID] == nil {
		// The user deleted the chat that drives it, which ends it: nobody gathers what the others do.
		sc.left = &departure{it: sc.it, at: sc.now, sessions: sc.exec.Sessions()}
		if err := sc.hold(sc.it.GetId()); err != nil {
			return "", err
		}
	}
	out := sc.exec.Advance(sc.view)
	for _, taskID := range slices.Sorted(maps.Keys(out.Subtasks)) {
		if err := sc.set(sc.tree.Task(taskID), out.Subtasks[taskID]); err != nil {
			return "", err
		}
	}
	if out.Status != sc.it.GetStatus() {
		if err := sc.set(sc.it, out.Status); err != nil {
			return "", err
		}
		if err := sc.follow(sc.it); err != nil {
			return "", err
		}
	}
	if err := sc.save(sc.exec); err != nil {
		return "", err
	}
	return sc.told(out.News), sc.changed(sc.it)
}

// changes tells whether anything follows from the execution as it stands, and whether to look again
// soon. The scene is spent.
func (sc *scene) changes() (changes, soon bool) {
	before := sc.exec.Clone()
	out := sc.exec.Advance(sc.view)
	return len(out.Subtasks) > 0 || out.Status != sc.it.GetStatus() || !out.News.Empty() || !same(before, sc.exec), out.Soon
}

// same tells whether two states of an execution are the same.
func same(a, b *taskrun.Execution) bool {
	return a.State == b.State && a.SessionID == b.SessionID && a.Briefed == b.Briefed && a.Blocked == b.Blocked &&
		slices.EqualFunc(a.Parts, b.Parts, func(x, y *taskrun.Part) bool { return *x == *y }) &&
		slices.EqualFunc(a.Reviews, b.Reviews, func(x, y *taskrun.Review) bool { return *x == *y })
}

// send keeps a message for a session of the execution, which it is given once the unit of work is
// kept. from is empty for the service.
func (sc *scene) send(from, name, to, text string) error {
	m := &taskrun.Message{TaskID: sc.it.GetId(), From: from, FromName: name, To: to, Text: text}
	return sc.tx.Executions().AddMessage(sc.ctx, sc.userID, m) //nolint:wrapcheck // the error of the repository
}

// tell keeps a message of the service for the driver; an empty one is none.
func (sc *scene) tell(text string) error {
	if text == "" || sc.exec.SessionID == "" {
		return nil
	}
	return sc.send("", serviceName, sc.exec.SessionID, text)
}
