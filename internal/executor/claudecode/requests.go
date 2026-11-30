package claudecode

import (
	"context"
	"fmt"
	"strconv"
	"strings"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	_ executor.ModelLister   = (*run)(nil)
	_ executor.CommandLister = (*run)(nil)
	_ executor.Rewinder      = (*run)(nil)
	_ executor.Forker        = (*run)(nil)
)

// rewindModes are the modes of a rewind in the protocol of the runner.
var rewindModes = map[hubloov1.RewindMode]runnerv1.RewindMode{
	hubloov1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE: runnerv1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE,
	hubloov1.RewindMode_REWIND_MODE_CONVERSATION:          runnerv1.RewindMode_REWIND_MODE_CONVERSATION,
	hubloov1.RewindMode_REWIND_MODE_CODE:                  runnerv1.RewindMode_REWIND_MODE_CODE,
}

func (r *run) Models(ctx context.Context) ([]*hubloov1.Model, error) {
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		return &runnerv1.Command{Command: &runnerv1.Command_ListModels{
			ListModels: &runnerv1.ListModels{RequestId: requestID},
		}}
	})
	if err != nil {
		return nil, err
	}
	return menuModels(reply.GetModels().GetModels(), r.provider), nil
}

func (r *run) Commands(ctx context.Context) ([]*hubloov1.Command, error) {
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		return &runnerv1.Command{Command: &runnerv1.Command_ListCommands{
			ListCommands: &runnerv1.ListCommands{RequestId: requestID},
		}}
	})
	if err != nil {
		return nil, err
	}
	commands := []*hubloov1.Command{}
	for _, c := range reply.GetCommands().GetCommands() {
		// The app is no terminal: a command of the terminal would do nothing there.
		if c.GetTerminalOnly() || offTheApp(c.GetName()) {
			continue
		}
		kind := hubloov1.CommandKind_COMMAND_KIND_COMMAND
		if c.GetSkill() {
			kind = hubloov1.CommandKind_COMMAND_KIND_SKILL
		}
		commands = append(commands, &hubloov1.Command{
			Name:         c.GetName(),
			Description:  c.GetDescription(),
			ArgumentHint: c.GetArgumentHint(),
			Aliases:      c.GetAliases(),
			Kind:         kind,
			Builtin:      c.GetBuiltin(),
		})
	}
	return commands, nil
}

// offTheApp tells the commands Claude Code does not mark as the terminal's that the app has no
// use for either: the dump of its memory, and the internal ones, such as those of the sessions a
// server launches, whose name starts with two underscores.
func offTheApp(name string) bool {
	return name == "heapdump" || strings.HasPrefix(name, "__")
}

func (r *run) Rewind(
	ctx context.Context, clientMessageID string, mode hubloov1.RewindMode,
) (executor.RewindResult, error) {
	runnerMode, ok := rewindModes[mode]
	if !ok {
		return executor.RewindResult{}, fmt.Errorf("%w: no rewind mode", executor.ErrRefused)
	}
	if clientMessageID == "" {
		return executor.RewindResult{}, fmt.Errorf("%w: no message to rewind to", executor.ErrRefused)
	}
	// A refused rewind may still have brought the files back: its reply says so. A rewind of the
	// conversation posts Rewound once its reply comes, in the order of the events of the runner:
	// after the items of the turn it interrupted.
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		if mode != hubloov1.RewindMode_REWIND_MODE_CODE {
			r.rewinds[requestID] = executor.Rewound{ClientMessageID: clientMessageID}
		}
		return &runnerv1.Command{Command: &runnerv1.Command_Rewind{Rewind: &runnerv1.Rewind{
			RequestId: requestID, MessageId: clientMessageID, Mode: runnerMode,
		}}}
	})
	rewound := reply.GetRewound()
	return executor.RewindResult{
		FilesChanged: rewound.GetFilesChanged(),
		Insertions:   int(rewound.GetInsertions()),
		Deletions:    int(rewound.GetDeletions()),
		SkippedLinks: int(rewound.GetSkippedLinks()),
	}, err
}

func (r *run) Fork(ctx context.Context, clientMessageID string) (string, error) {
	if clientMessageID == "" {
		return "", fmt.Errorf("%w: no message to fork from", executor.ErrRefused)
	}
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		return &runnerv1.Command{Command: &runnerv1.Command_Fork{Fork: &runnerv1.Fork{
			RequestId: requestID, MessageId: clientMessageID,
		}}}
	})
	if err != nil {
		return "", err
	}
	return reply.GetForked().GetSessionId(), nil
}

// request sends the command build makes with a new request id, and waits for its Reply: a Reply
// with an error is ErrRefused, returned with the Reply, which may say what was done before the
// failure; a runner that exits before it is ErrStopped.
func (r *run) request(ctx context.Context, build func(requestID string) *runnerv1.Command) (*runnerv1.Reply, error) {
	if err := ctx.Err(); err != nil {
		return nil, fmt.Errorf("wait for the runner: %w", err)
	}
	requestID := "req_" + strconv.FormatUint(r.requests.Add(1), 10)
	answered := make(chan *runnerv1.Reply, 1)
	r.mu.Lock()
	if r.exited {
		r.mu.Unlock()
		return nil, executor.ErrStopped
	}
	r.replies[requestID] = answered
	if err := r.send(ctx, build(requestID)); err != nil {
		delete(r.replies, requestID)
		r.mu.Unlock()
		return nil, err
	}
	r.mu.Unlock()
	select {
	case reply, ok := <-answered:
		if !ok {
			return nil, executor.ErrStopped
		}
		if reply.GetError() != "" {
			return reply, fmt.Errorf("%w: %s", executor.ErrRefused, reply.GetError())
		}
		return reply, nil
	case <-ctx.Done():
		r.mu.Lock()
		delete(r.replies, requestID)
		r.mu.Unlock()
		return nil, fmt.Errorf("wait for the runner: %w", ctx.Err())
	}
}

// resolve hands a Reply to the request waiting for it; one nobody waits for any more is dropped.
func (r *run) resolve(reply *runnerv1.Reply) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if rewound, ok := r.rewinds[reply.GetRequestId()]; ok {
		delete(r.rewinds, reply.GetRequestId())
		if reply.GetError() == "" {
			rewound.Dropped = r.t.drop(reply.GetRewound().GetDroppedMessageIds())
			r.post([]executor.Update{rewound})
		}
	}
	if answered, ok := r.replies[reply.GetRequestId()]; ok {
		delete(r.replies, reply.GetRequestId())
		answered <- reply
	}
}

// abandonReplies wakes the requests still waiting once the runner has exited: no Reply will come.
// It is called with mu held.
func (r *run) abandonReplies() {
	for requestID, answered := range r.replies {
		delete(r.replies, requestID)
		close(answered)
	}
}
