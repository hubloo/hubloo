package inspector

import (
	"context"
	"fmt"
	"time"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/store"
)

// restoreOnce reads back, on its own goroutine, the usage of a session whose agent has reported
// none since the service started, once.
func (i *inspector) restoreOnce(f *followed) {
	f.mu.Lock()
	due := !f.usageKnown && !f.restoring
	f.restoring = f.restoring || due
	f.mu.Unlock()
	if !due || !i.enter() {
		return
	}
	go i.restore(f)
}

// restore reads back from the conversation the context the last turn of the agent left and how
// long it worked, unless the agent reported its usage meanwhile, then runs the modules.
func (i *inspector) restore(f *followed) {
	defer i.callbacks.Done()
	usage, worked, err := i.readUsage(i.ctx, f)
	f.mu.Lock()
	restored := err == nil && !f.usageKnown
	if restored {
		f.usage, f.usageKnown = usage, true
		// The turns that ended since the service started are in the conversation too.
		f.worked = max(f.worked, worked)
	}
	f.restoring = false
	f.mu.Unlock()
	if err != nil {
		f.log.Warn().Err(err).Msg("read back the usage of the session")
		return
	}
	if restored {
		i.refresh(i.ctx, f, nil)
	}
}

// readUsage returns the usage the last turn of the agent of a session left, and the sum of the
// durations of its turns; the turns of its sub-agents count in neither.
func (i *inspector) readUsage(ctx context.Context, f *followed) (executor.Usage, time.Duration, error) {
	var (
		usage  executor.Usage
		worked time.Duration
	)
	err := i.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		usage, worked = executor.Usage{}, 0
		found := false
		var before int64
		for {
			page, more, err := tx.Items().ListPage(ctx, f.userID, f.id, before, item.MaxPageLimit)
			if err != nil {
				return err //nolint:wrapcheck // wrapped below
			}
			for j := len(page) - 1; j >= 0; j-- {
				ended := page[j].GetTurnEnded()
				if ended == nil || page[j].GetAgentId() != "" {
					continue
				}
				worked += time.Duration(ended.GetDurationMs()) * time.Millisecond
				if !found {
					usage, found = usageOf(ended), true
				}
			}
			if !more || len(page) == 0 {
				return nil
			}
			before = page[0].GetPosition()
		}
	})
	if err != nil {
		return executor.Usage{}, 0, fmt.Errorf("read the conversation: %w", err)
	}
	return usage, worked, nil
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
