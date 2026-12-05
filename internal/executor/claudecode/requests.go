package claudecode

import (
	"context"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"unicode"

	"github.com/hubloo/hubloo/internal/executor"
	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	_ executor.ModelLister   = (*run)(nil)
	_ executor.CommandLister = (*run)(nil)
	_ executor.Rewinder      = (*run)(nil)
	_ executor.Forker        = (*run)(nil)
	_ executor.Withdrawer    = (*run)(nil)
	_ executor.Continuer     = (*run)(nil)
	_ executor.NowSender     = (*run)(nil)
)

// rewindModes are the modes of a rewind in the protocol of the runner.
var rewindModes = map[hubloov1.RewindMode]runnerv1.RewindMode{
	hubloov1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE: runnerv1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE,
	hubloov1.RewindMode_REWIND_MODE_CONVERSATION:          runnerv1.RewindMode_REWIND_MODE_CONVERSATION,
	hubloov1.RewindMode_REWIND_MODE_CODE:                  runnerv1.RewindMode_REWIND_MODE_CODE,
}

// Models gives the menu of the models without the row that stands for the default, which names no
// model and resolves to the default of the account rather than to what the settings of the machine
// name. It tells instead what the agent runs, for display: the default model and effort when the
// agent was given neither, the effort it runs with when it was given none.
func (r *run) Models(ctx context.Context) (*hubloov1.ListModelsResponse, error) {
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		return &runnerv1.Command{Command: &runnerv1.Command_ListModels{
			ListModels: &runnerv1.ListModels{RequestId: requestID},
		}}
	})
	if err != nil {
		return nil, err
	}
	list := reply.GetModels()
	infos := make([]*runnerv1.ModelInfo, 0, len(list.GetModels()))
	for _, info := range list.GetModels() {
		if info.GetValue() != defaultModelValue {
			infos = append(infos, info)
		}
	}
	resp := &hubloov1.ListModelsResponse{Models: menuModels(infos, r.provider)}
	namedModel, namedEffort := r.namedModel.Load(), r.namedEffort.Load()
	if !namedModel {
		resp.DefaultModel = r.runningModel(list)
	}
	if !namedEffort {
		resp.RunningEffort = list.GetAppliedEffort()
		if !namedModel {
			resp.DefaultEffort = list.GetAppliedEffort()
		}
	}
	return resp, nil
}

// runningModel is the model the agent runs as Claude Code applies it, else as it declared it as
// its last turn started; with the context window the settings of the machine name only when the
// model they name is the one that runs, which the environment of the session may override.
func (r *run) runningModel(list *runnerv1.ModelList) string {
	model := list.GetAppliedModel()
	if model == "" {
		r.mu.Lock()
		model = r.t.model
		r.mu.Unlock()
	}
	if model == "" || strings.HasSuffix(model, "]") {
		return model
	}
	configured := list.GetConfiguredModel()
	window := contextWindow.FindString(configured)
	if window == "" || !resolvesTo(strings.TrimSuffix(configured, window), model, list.GetModels()) {
		return model
	}
	return model + strings.ToLower(window)
}

// resolvesTo tells whether the model name, an alias such as opus or a full identifier, stands for
// the model that runs, as the rows of the menu resolve the aliases.
func resolvesTo(name, model string, infos []*runnerv1.ModelInfo) bool {
	if strings.EqualFold(name, model) {
		return true
	}
	for _, info := range infos {
		if strings.EqualFold(info.GetValue(), name) && strings.EqualFold(info.GetResolvedModel(), model) {
			return true
		}
	}
	return false
}

// defaultModelValue is the value of the row of the menu of Claude Code that stands for its default
// model.
const defaultModelValue = "default"

// contextWindow reads the context window a model of the settings asks for, such as [1m] in
// opus[1m].
var contextWindow = regexp.MustCompile(`(?i)\[\d+[km]\]$`)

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
		return executor.RewindResult{}, &executor.RefusalError{Reason: "no rewind mode"}
	}
	if clientMessageID == "" {
		return executor.RewindResult{}, &executor.RefusalError{Reason: "no message to rewind to"}
	}
	// A refused rewind may still have brought the files back: its reply says so. A rewind of the
	// conversation posts Rewound once its reply comes, in the order of the events of the runner:
	// after the items of the turn it interrupted.
	again := r.againKey(clientMessageID)
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		if mode != hubloov1.RewindMode_REWIND_MODE_CODE {
			r.rewinds[requestID] = executor.Rewound{ClientMessageID: clientMessageID}
		}
		return &runnerv1.Command{Command: &runnerv1.Command_Rewind{Rewind: &runnerv1.Rewind{
			RequestId: requestID, MessageId: clientMessageID, Mode: runnerMode, AgainMessageId: again,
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
		return "", &executor.RefusalError{Reason: "no message to fork from"}
	}
	again := r.againKey(clientMessageID)
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		return &runnerv1.Command{Command: &runnerv1.Command_Fork{Fork: &runnerv1.Fork{
			RequestId: requestID, MessageId: clientMessageID, AgainMessageId: again,
		}}}
	})
	if err != nil {
		return "", err
	}
	return reply.GetForked().GetSessionId(), nil
}

// Withdraw asks the runner to take the message back. A message withdrawn posts Withdrawn once the
// reply comes, in the order of the events of the runner: after what the agent said before. A
// repeat, sent when the answer was lost, finds it withdrawn.
func (r *run) Withdraw(ctx context.Context, clientMessageID string) (bool, error) {
	if clientMessageID == "" {
		return false, nil
	}
	r.mu.Lock()
	again := r.withdrawn[clientMessageID]
	r.mu.Unlock()
	if again {
		return true, nil
	}
	key := r.messageKey(clientMessageID)
	reply, err := r.request(ctx, func(requestID string) *runnerv1.Command {
		r.withdrawals[requestID] = withdrawal{key: key, clientMessageID: clientMessageID}
		return &runnerv1.Command{Command: &runnerv1.Command_Withdraw{Withdraw: &runnerv1.Withdraw{
			RequestId: requestID, MessageId: key,
		}}}
	})
	if err != nil {
		return false, err
	}
	return reply.GetWithdrawn().GetWithdrawn(), nil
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
			return reply, &executor.RefusalError{Reason: refusalReason(reply.GetError())}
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
			r.t.endLeftTurn()
			// The agent that resumed the conversation runs in a new process: the one before
			// stopped its tasks as it exited.
			r.t.endBackground()
			r.t.cacheLost()
			r.post(append(r.t.flush(), rewound))
		}
	}
	if w, ok := r.withdrawals[reply.GetRequestId()]; ok {
		delete(r.withdrawals, reply.GetRequestId())
		if reply.GetWithdrawn().GetWithdrawn() {
			r.withdrawn[w.clientMessageID] = true
			r.post(r.t.takeBack(w.key))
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

// maxReason bounds the reason of a refusal, in runes.
const maxReason = 300

var (
	// quoted matches a text between quotes, which may be anything the agent read.
	quoted = regexp.MustCompile("\"[^\"]*\"|`[^`]*`")
	// pathLike matches a word holding a path separator.
	pathLike = regexp.MustCompile(`\S*[/\\]\S*`)
)

// refusalReason keeps of what the runner says of a refusal what names the request, such as the
// identifier of a message: its quotes and paths are taken out, it is kept on one line and bounded.
func refusalReason(said string) string {
	reason := quoted.ReplaceAllString(said, "…")
	reason = pathLike.ReplaceAllString(reason, "<path>")
	reason = strings.Join(strings.FieldsFunc(reason, func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsControl(r)
	}), " ")
	if runes := []rune(reason); len(runes) > maxReason {
		reason = string(runes[:maxReason]) + "…"
	}
	return reason
}
