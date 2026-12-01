package inspector

import (
	"context"
	"errors"
	"fmt"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/store"
)

// show brings the modules of a session the app shows up to date, on its own goroutine: it reads
// back the usage of a session whose agent has reported none since the service started, once, and
// otherwise runs the modules again, for the limits of the account may have changed meanwhile.
func (i *inspector) show(f *followed) {
	if !i.enter() {
		return
	}
	f.mu.Lock()
	due := !f.usageKnown && !f.restoring
	f.restoring = f.restoring || due
	f.mu.Unlock()
	go func() {
		defer i.callbacks.Done()
		if due {
			i.restore(f)
		}
		i.refresh(i.ctx, f, nil)
	}()
}

// restore reads back from the conversation the context the last turn of the agent left, unless
// the agent reported its usage meanwhile. A read that fails leaves the context as the app holds
// it.
func (i *inspector) restore(f *followed) {
	usage, err := i.readUsage(i.ctx, f)
	f.mu.Lock()
	if err == nil && !f.usageKnown {
		f.usage, f.usageKnown = usage, true
	}
	f.restoring = false
	f.mu.Unlock()
	if err != nil {
		f.log.Warn().Err(err).Msg("read back the usage of the session")
	}
}

// readUsage returns the usage the last turn of the agent of a session left, from the end of its
// conversation; the turns of its sub-agents do not count. A session that never ended a turn in the
// service, such as one imported from the history of the executor, has it read from the
// conversation the executor keeps; without either, the session left no context.
func (i *inspector) readUsage(ctx context.Context, f *followed) (executor.Usage, error) {
	var (
		usage      executor.Usage
		found      bool
		executorID string
	)
	err := i.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		usage, found, executorID = executor.Usage{}, false, ""
		var before int64
		for {
			page, more, err := tx.Items().ListPage(ctx, f.userID, f.id, before, item.MaxPageLimit)
			if err != nil {
				return err //nolint:wrapcheck // wrapped below
			}
			for j := len(page) - 1; j >= 0; j-- {
				if ended := page[j].GetTurnEnded(); ended != nil && page[j].GetAgentId() == "" {
					usage, found = usageOf(ended), true
					return nil
				}
			}
			if !more || len(page) == 0 {
				break
			}
			before = page[0].GetPosition()
		}
		var err error
		executorID, _, err = tx.Sessions().ExecutorSessionID(ctx, f.userID, f.id)
		return err //nolint:wrapcheck // wrapped below
	})
	if err != nil {
		return executor.Usage{}, fmt.Errorf("read the conversation: %w", err)
	}
	if found || executorID == "" {
		return usage, nil
	}
	return i.historyUsage(ctx, executorID)
}

// historyUsage is the context the last call of the agent left in the conversation the executor
// keeps under executorID; none when the executor keeps no such conversation. The window is guessed
// from the name of the model, and a context past it can only fit a window of a million tokens.
func (i *inspector) historyUsage(ctx context.Context, executorID string) (executor.Usage, error) {
	conv, err := i.conversations.Get(ctx, executorID)
	if errors.Is(err, history.ErrConversationNotFound) {
		return executor.Usage{}, nil
	}
	if err != nil {
		return executor.Usage{}, fmt.Errorf("read the conversation of the executor: %w", err)
	}
	if conv.ContextTokens <= 0 {
		return executor.Usage{}, nil
	}
	window := contextWindow(conv.Model)
	if conv.ContextTokens > window {
		window = millionWindow
	}
	return executor.Usage{ContextTokens: conv.ContextTokens, ContextWindow: window}, nil
}

// usageOf is the context a turn left: what its last call read and wrote, else everything the
// turn read, which overstates a turn of several calls.
func usageOf(ended *hubloov1.TurnEnded) executor.Usage {
	tokens := ended.GetContextTokens()
	if tokens <= 0 {
		tokens = ended.GetInputTokens() + ended.GetCacheReadTokens() + ended.GetCacheWriteTokens()
	}
	return executor.Usage{ContextTokens: tokens, ContextWindow: ended.GetContextWindow()}
}
