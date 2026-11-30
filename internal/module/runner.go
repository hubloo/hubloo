package module

import (
	"context"
	"errors"
	"fmt"
	"sync"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Runner computes the blocks of the sessions and tells what changed.
type Runner interface {
	// Run computes every block active for the session and returns the states that changed since
	// the last run: a block that has nothing to show any more comes with an empty view, once. A
	// block that fails keeps its last state; its error is joined to the others.
	Run(ctx context.Context, in Input) ([]*hubloov1.ModuleState, error)
	// Action runs an action of a block active for the session.
	Action(ctx context.Context, in Input, moduleID, actionID string) error
	// Forget drops what the runner remembers of a session, once it is gone.
	Forget(sessionID string)
}

// shown is the last state sent for a block; a nil view is a removal.
type shown struct {
	view    *hubloov1.View
	version int64
}

type runner struct {
	registry Registry
	mu       sync.Mutex
	// sessions holds, per session then per block, the last state sent.
	sessions map[string]map[string]shown
}

// NewRunner returns a runner over the blocks of the registry.
func NewRunner(registry Registry) Runner {
	return &runner{registry: registry, sessions: map[string]map[string]shown{}}
}

func (r *runner) Run(ctx context.Context, in Input) ([]*hubloov1.ModuleState, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	last := r.sessions[in.SessionID]
	if last == nil {
		last = map[string]shown{}
		r.sessions[in.SessionID] = last
	}
	var (
		changed []*hubloov1.ModuleState
		errs    []error
	)
	for _, b := range r.registry.Blocks() {
		var view *hubloov1.View
		if in.Has(b.Requires()...) {
			computed, err := b.Compute(ctx, in)
			if err != nil {
				errs = append(errs, fmt.Errorf("compute %s: %w", b.ID(), err))
				continue
			}
			view = computed
		}
		previous, known := last[b.ID()]
		if view == nil && !known {
			continue
		}
		if known && proto.Equal(previous.view, view) {
			continue
		}
		state := &hubloov1.ModuleState{
			ModuleId:  b.ID(),
			SessionId: in.SessionID,
			Version:   nextVersion(previous.version, in),
			View:      view,
			Order:     b.Order(),
		}
		changed = append(changed, state)
		// A removal stays recorded with its version, so the block that comes back gets a higher one
		// than the removal the app kept.
		last[b.ID()] = shown{view: view, version: state.GetVersion()}
	}
	return changed, errors.Join(errs...)
}

// nextVersion follows the clock so the versions keep increasing across restarts of the service,
// which forget the last one, and never repeats one when the clock stands still.
func nextVersion(previous int64, in Input) int64 {
	return max(previous+1, in.Now.UnixMicro())
}

func (r *runner) Action(ctx context.Context, in Input, moduleID, actionID string) error {
	b, ok := r.registry.Block(moduleID)
	if !ok || !in.Has(b.Requires()...) {
		return fmt.Errorf("module %s: %w", moduleID, ErrModuleNotFound)
	}
	actor, ok := b.(Actor)
	if !ok {
		return fmt.Errorf("module %s action %s: %w", moduleID, actionID, ErrActionNotFound)
	}
	if err := actor.Action(ctx, in, actionID); err != nil {
		return fmt.Errorf("module %s action %s: %w", moduleID, actionID, err)
	}
	return nil
}

func (r *runner) Forget(sessionID string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.sessions, sessionID)
}
