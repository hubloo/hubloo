package claudecode

import (
	"context"
	"crypto/rand"
	"fmt"
	"sync"
	"sync/atomic"
	"time"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// run is a Claude Code agent in its runner. One goroutine reads the runner and the clock into the
// translator; the updates go through an unbounded outbox, so that neither the runner nor a caller
// ever waits for the reader of Updates.
type run struct {
	process Process
	caller  toolCaller
	// exitWait is how long a runner that closed its output is given to exit, for its status.
	exitWait time.Duration
	// ctx bounds the calls of tools, cancelled once the runner has exited.
	ctx    context.Context //nolint:containedctx // the lifetime of the run, not of a call
	cancel context.CancelFunc
	calls  sync.WaitGroup
	// calling holds the cancel of each call of a tool under way, by invocation id: the runner may
	// abandon one while the others go on.
	callingMu sync.Mutex
	calling   map[string]context.CancelFunc

	// provider serves the models of the agent, as the environment of the session says; empty
	// when the identifiers of the models tell.
	provider string
	// namedModel tells that the agent runs a model it was given, at its start or since, and
	// namedEffort an effort it was given at its start: what it applies then is no default.
	namedModel  atomic.Bool
	namedEffort atomic.Bool

	// mu guards the translator, exited and replies, and orders the commands with what they
	// produce.
	mu     sync.Mutex
	t      *translator
	exited bool
	// replies wait for the Reply of each request sent, by request id; closed when the runner
	// exits first.
	replies map[string]chan *runnerv1.Reply
	// rewinds hold the Rewound each rewind of the conversation posts once its reply comes, by
	// request id.
	rewinds map[string]executor.Rewound
	// withdrawals hold the message of the user each withdrawal takes back, by request id; withdrawn
	// the messages taken back since they were last given, by ClientMessageID, which a repeat finds
	// withdrawn.
	withdrawals map[string]withdrawal
	withdrawn   map[string]bool
	requests    atomic.Uint64

	outMu   sync.Mutex
	outbox  []executor.Update
	closing bool
	wake    chan struct{}

	updates  chan executor.Update
	loopDone chan struct{}
}

func startRun(
	ctx context.Context, process Process, t *translator, caller toolCaller, provider string,
	ticks <-chan time.Time, stopTicks func(), exitWait time.Duration,
) *run {
	ctx, cancel := context.WithCancel(ctx)
	r := &run{
		ctx:         ctx,
		cancel:      cancel,
		caller:      caller,
		process:     process,
		provider:    provider,
		exitWait:    exitWait,
		t:           t,
		calling:     map[string]context.CancelFunc{},
		replies:     map[string]chan *runnerv1.Reply{},
		rewinds:     map[string]executor.Rewound{},
		wake:        make(chan struct{}, 1),
		withdrawals: map[string]withdrawal{},
		withdrawn:   map[string]bool{},
		updates:     make(chan executor.Update),
		loopDone:    make(chan struct{}),
	}
	r.post(t.started())
	go r.pump()
	go r.loop(ticks, stopTicks)
	return r
}

// loop feeds the translator until the runner has exited.
func (r *run) loop(ticks <-chan time.Time, stopTicks func()) {
	defer close(r.loopDone)
	defer stopTicks()
	defer r.calls.Wait()
	defer r.cancel()
	events := r.process.Events()
	for {
		select {
		case ev, ok := <-events:
			if !ok {
				why := r.exitStatus()
				r.mu.Lock()
				r.exited = true
				r.post(r.t.lost(why))
				r.abandonReplies()
				r.mu.Unlock()
				r.closeOutbox()
				return
			}
			if inv := ev.GetToolInvocation(); inv != nil {
				r.callTool(inv)
			}
			if c := ev.GetToolCancelled(); c != nil {
				r.endCall(c.GetInvocationId())
			}
			if reply := ev.GetReply(); reply != nil {
				r.resolve(reply)
				continue
			}
			r.mu.Lock()
			if d := ev.GetMessageDropped(); d.GetWithdrawn() {
				// A repeat of the withdrawal finds it withdrawn.
				r.withdrawn[d.GetMessageId()] = true
			}
			updates := r.t.event(ev)
			_, exited := ev.GetEvent().(*runnerv1.Event_Exited)
			r.exited = r.exited || exited
			r.post(updates)
			if exited {
				r.abandonReplies()
			}
			r.mu.Unlock()
			if exited {
				r.closeOutbox()
				// Nothing follows Exited; the runner is still read so that it never blocks.
				go func() {
					for range events { //nolint:revive // drained on purpose
					}
				}()
				return
			}
		case now := <-ticks:
			r.mu.Lock()
			r.post(r.t.tick(now))
			r.compactWhileIdle(now)
			r.mu.Unlock()
		}
	}
}

// callTool runs a tool of hubloo away from the loop, which goes on reading the runner meanwhile, and
// answers the runner with its result.
func (r *run) callTool(inv *runnerv1.ToolInvocation) {
	id := inv.GetInvocationId()
	ctx, cancel := context.WithCancel(r.ctx)
	r.callingMu.Lock()
	r.calling[id] = cancel
	r.callingMu.Unlock()
	r.calls.Go(func() {
		defer r.endCall(id)
		// A runner that exited meanwhile needs no answer; one that abandoned the call ignores it.
		_ = r.command(r.ctx, r.caller.call(ctx, inv))
	})
}

// endCall cancels the call of a tool invocationID names and forgets it, once the call returned or
// the runner abandoned it: a tool that waits for the user stops waiting.
func (r *run) endCall(invocationID string) {
	r.callingMu.Lock()
	cancel, ok := r.calling[invocationID]
	delete(r.calling, invocationID)
	r.callingMu.Unlock()
	if ok {
		cancel()
	}
}

// exitStatus says how a runner that closed its output without a word exited, waiting a little for
// it to exit: its status tells a crash from a runner that exited cleanly but lost its last frame.
func (r *run) exitStatus() string {
	waited := make(chan error, 1)
	go func() { waited <- r.process.Wait() }()
	timer := time.NewTimer(r.exitWait)
	defer timer.Stop()
	select {
	case err := <-waited:
		if err != nil {
			return err.Error()
		}
		return "the runner exited with status 0 without saying why"
	case <-timer.C:
	}
	// A runner that lives on without its output would drive the agent of the session beside the
	// next one: it is killed with its children, at once, by a stop whose context is already done.
	killed, kill := context.WithCancel(context.Background())
	kill()
	if err := r.process.Stop(killed); err != nil {
		return "the runner closed its output but did not exit, and could not be killed: " + err.Error()
	}
	return "the runner closed its output but did not exit: killed"
}

// post queues updates for the reader. It is called with mu held, so that the updates leave in the
// order the translator produced them; it only ever takes outMu, which is never held for long.
func (r *run) post(updates []executor.Update) {
	if len(updates) == 0 {
		return
	}
	r.outMu.Lock()
	r.outbox = append(r.outbox, updates...)
	r.outMu.Unlock()
	r.signal()
}

func (r *run) closeOutbox() {
	r.outMu.Lock()
	r.closing = true
	r.outMu.Unlock()
	r.signal()
}

func (r *run) signal() {
	select {
	case r.wake <- struct{}{}:
	default:
	}
}

// pump hands the outbox to the reader of Updates, and closes Updates once the run is over.
func (r *run) pump() {
	for {
		r.outMu.Lock()
		batch, closing := r.outbox, r.closing
		r.outbox = nil
		r.outMu.Unlock()
		if len(batch) == 0 {
			if closing {
				close(r.updates)
				return
			}
			<-r.wake
			continue
		}
		for _, update := range batch {
			r.updates <- update
		}
	}
}

func (r *run) Updates() <-chan executor.Update { return r.updates }

func (r *run) Send(ctx context.Context, clientMessageID, text string, images []executor.Image, now bool) error {
	return r.give(ctx, clientMessageID, clientMessageID, text, images, now)
}

func (r *run) SendAgain(ctx context.Context, clientMessageID, text string, images []executor.Image) error {
	return r.give(ctx, newMessageID(), clientMessageID, text, images, false)
}

// give gives the agent a message of the user under key, the identifier the agent echoes when it
// takes it.
func (r *run) give(
	ctx context.Context, key, clientMessageID, text string, images []executor.Image, now bool,
) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.exited {
		return executor.ErrStopped
	}
	if r.t.knows(clientMessageID) {
		return nil
	}
	// A message the app gave no identifier still needs one, or it would wait in the queue forever.
	if key == "" {
		key = newMessageID()
	}
	send := &runnerv1.Send{Id: key, Text: text, Now: now}
	var previews []*hubloov1.ImagePreview
	for _, img := range images {
		send.Images = append(send.Images, &runnerv1.Image{MediaType: img.MediaType, Data: img.Data})
		previews = append(previews, img.Preview)
	}
	// The runner gives a message sent now next, interrupting the turn under way if there is one.
	if err := r.send(ctx, &runnerv1.Command{Command: &runnerv1.Command_Send{Send: send}}); err != nil {
		return err
	}
	delete(r.withdrawn, clientMessageID)
	updates, _ := r.t.userSent(key, clientMessageID, text, previews...)
	if now {
		r.t.next(key)
	}
	r.post(updates)
	return nil
}

// Continue gives the agent the request to go on with the turn a restart cut short, as a message
// of the service the agent keeps as one nobody typed: the conversation shows no message of the
// user for it.
func (r *run) Continue(ctx context.Context) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.exited {
		return executor.ErrStopped
	}
	key := newMessageID()
	send := &runnerv1.Send{Id: key, Text: continuePrompt, Synthetic: true}
	if err := r.send(ctx, &runnerv1.Command{Command: &runnerv1.Command_Send{Send: send}}); err != nil {
		return err
	}
	r.post(r.t.continued(key))
	return nil
}

// compactWhileIdle has the idle agent compact its conversation once the translator says the cache
// of the model is about to expire, as Claude Code does in a terminal but not under the SDK: the
// next message then sends a summary rather than the whole conversation again, written to the cache
// at full price. The command is a message of the service the agent keeps as one nobody typed, in a
// turn the session does not show. It is called with mu held.
func (r *run) compactWhileIdle(now time.Time) {
	if r.exited || !r.t.idleCompactionDue(now) {
		return
	}
	key := newMessageID()
	send := &runnerv1.Send{Id: key, Text: idleCompactionText, Synthetic: true}
	// A runner that cannot take the command is going away: its agent is not compacted, and the
	// translator, which asks once per call of the agent, does not ask again before the next.
	if r.send(r.ctx, &runnerv1.Command{Command: &runnerv1.Command_Send{Send: send}}) != nil {
		return
	}
	r.post(r.t.compactingWhileIdle(key))
}

func (r *run) Interrupt(ctx context.Context, queued []string) error {
	keys := make([]string, 0, len(queued))
	for _, clientMessageID := range queued {
		keys = append(keys, r.messageKey(clientMessageID))
	}
	return r.command(ctx, &runnerv1.Command{Command: &runnerv1.Command_Interrupt{
		Interrupt: &runnerv1.Interrupt{QueuedIds: keys},
	}})
}

// SendNow asks the runner to have the agent take the message at once, under the identifier the
// agent knows it by.
func (r *run) SendNow(ctx context.Context, clientMessageID string) error {
	key := r.messageKey(clientMessageID)
	return r.command(ctx, &runnerv1.Command{Command: &runnerv1.Command_SendNow{
		SendNow: &runnerv1.SendNow{MessageId: key},
	}})
}

func (r *run) Answer(ctx context.Context, answer executor.Answer) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.exited {
		return executor.ErrStopped
	}
	p, ok := r.t.pendingPermission(answer.RequestID)
	if !ok {
		return fmt.Errorf("%w: %q", executor.ErrUnknownPermission, answer.RequestID)
	}
	d, err := decision(p, answer)
	if err != nil {
		return err
	}
	if err := r.send(ctx, &runnerv1.Command{Command: &runnerv1.Command_PermissionDecision{PermissionDecision: d}}); err != nil {
		return err
	}
	r.post(r.t.answered(answer.RequestID, answer.Allow))
	return nil
}

// SetModel switches the agent to model. Leaving the model to the settings of the machine is
// unsupported: the SDK takes no model to mean the default of the account, not the model the
// settings name, which the runner gives an agent started again with no model as it resumes. A run
// given a model since its start runs no default any more, and tells none.
func (r *run) SetModel(ctx context.Context, model string) error {
	if model == "" {
		return fmt.Errorf("%w: the settings of the machine name the model when the agent starts", executor.ErrUnsupported)
	}
	err := r.command(ctx, &runnerv1.Command{Command: &runnerv1.Command_SetModel{
		SetModel: &runnerv1.SetModel{Model: model},
	}})
	if err == nil {
		r.namedModel.Store(true)
		// The cache of a model serves no other.
		r.mu.Lock()
		r.t.cacheLost()
		r.mu.Unlock()
	}
	return err
}

// SetEffort is unsupported: the SDK takes the effort only when the agent starts.
func (r *run) SetEffort(context.Context, string) error {
	return fmt.Errorf("%w: the effort applies when the agent starts", executor.ErrUnsupported)
}

func (r *run) SetPermissionMode(ctx context.Context, mode string) error {
	return r.command(ctx, &runnerv1.Command{Command: &runnerv1.Command_SetPermissionMode{
		SetPermissionMode: &runnerv1.SetPermissionMode{Mode: mode},
	}})
}

func (r *run) Stop(ctx context.Context) error {
	r.mu.Lock()
	r.t.stop()
	r.mu.Unlock()
	if err := r.process.Stop(ctx); err != nil {
		return fmt.Errorf("stop the runner: %w", err)
	}
	select {
	case <-r.loopDone:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("wait for the runner to exit: %w", ctx.Err())
	}
}

// command sends a command that produces no update by itself.
func (r *run) command(ctx context.Context, command *runnerv1.Command) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.exited {
		return executor.ErrStopped
	}
	return r.send(ctx, command)
}

func (r *run) send(ctx context.Context, command *runnerv1.Command) error {
	if err := r.process.Send(ctx, command); err != nil {
		return fmt.Errorf("send a command to the runner: %w", err)
	}
	return nil
}

// withdrawal is a message of the user a withdrawal takes back: the identifier the agent was given
// it under, and the one the app gave it.
type withdrawal struct {
	key, clientMessageID string
}

// messageKey returns the identifier the agent knows the message of the user clientMessageID by: the
// one this agent was given it under, else the one of the app, under which an agent before was
// given it first.
func (r *run) messageKey(clientMessageID string) string {
	r.mu.Lock()
	defer r.mu.Unlock()
	if key, ok := r.t.keyOf(clientMessageID); ok {
		return key
	}
	return clientMessageID
}

// againKey returns the identifier this agent was given the message of the user clientMessageID
// under when it was given again under one of its own; empty when it was given under the one of
// the app, or not at all.
func (r *run) againKey(clientMessageID string) string {
	if key := r.messageKey(clientMessageID); key != clientMessageID {
		return key
	}
	return ""
}

// newMessageID returns a random UUID, the form the agent expects for the identifier of a message.
func newMessageID() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b) // never fails: crypto/rand panics rather than return an error
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:])
}
