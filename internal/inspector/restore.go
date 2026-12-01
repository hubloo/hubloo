package inspector

import (
	"context"
	"fmt"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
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
// conversation; the turns of its sub-agents do not count. A conversation without a turn ended left
// no context.
func (i *inspector) readUsage(ctx context.Context, f *followed) (executor.Usage, error) {
	var usage executor.Usage
	err := i.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		usage = executor.Usage{}
		var before int64
		for {
			page, more, err := tx.Items().ListPage(ctx, f.userID, f.id, before, item.MaxPageLimit)
			if err != nil {
				return err //nolint:wrapcheck // wrapped below
			}
			for j := len(page) - 1; j >= 0; j-- {
				if ended := page[j].GetTurnEnded(); ended != nil && page[j].GetAgentId() == "" {
					usage = usageOf(ended)
					return nil
				}
			}
			if !more || len(page) == 0 {
				return nil
			}
			before = page[0].GetPosition()
		}
	})
	if err != nil {
		return executor.Usage{}, fmt.Errorf("read the conversation: %w", err)
	}
	return usage, nil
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
