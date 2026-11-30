package module

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Runner computes the blocks of the sessions and tells what changed.
type Runner interface {
	// Run computes every block active for the session and returns the states that changed since
	// the last run: a block that has nothing to show any more comes with an empty view, once. The
	// first run of a session sends every block, the empty ones as removals. A block that fails
	// keeps its last state; its error is joined to the others. A block that needs a capability
	// the input does not know yet is skipped: it keeps the state the app holds until it is known.
	Run(ctx context.Context, in Input) ([]*hubloov1.ModuleState, error)
	// Action runs an action of a block active for the session.
	Action(ctx context.Context, in Input, moduleID, actionID string) error
	// States returns the last state sent of each block of the session that has something to
	// show, in the order of the inspector: what an app that reloads shows until the next run.
	States(sessionID string) []*hubloov1.ModuleState
	// Forget drops what the runner remembers of a session, once it is gone.
	Forget(sessionID string)
}

// shown is the last state sent for a block; a nil view is a removal.
type shown struct {
	view    *hubloov1.View
	version int64
	order   int32
	// unsure is a block not sent yet to a session the app may already hold a state of.
	unsure bool
}

// session is what the runner remembers of one session. Its lock serializes the runs of the
// session, so its states go out in the order of their versions, without holding up the others.
type session struct {
	mu sync.Mutex
	// blocks holds, per block, the last state sent.
	blocks map[string]shown
}

type runner struct {
	registry Registry
	// mu guards the map of the sessions only: no block computes under it.
	mu       sync.Mutex
	sessions map[string]*session
}

// NewRunner returns a runner over the blocks of the registry.
func NewRunner(registry Registry) Runner {
	return &runner{registry: registry, sessions: map[string]*session{}}
}

// session returns what the runner remembers of the session, met for the first time when nothing.
func (r *runner) session(sessionID string) *session {
	r.mu.Lock()
	defer r.mu.Unlock()
	s := r.sessions[sessionID]
	if s == nil {
		s = &session{blocks: map[string]shown{}}
		// What the app holds of a session the runner meets for the first time, after a restart or
		// Forget, is unknown: every block is sent once, a removal for those that show nothing.
		for _, b := range r.registry.Blocks() {
			s.blocks[b.ID()] = shown{unsure: true}
		}
		r.sessions[sessionID] = s
	}
	return s
}

func (r *runner) Run(ctx context.Context, in Input) ([]*hubloov1.ModuleState, error) {
	s := r.session(in.SessionID)
	s.mu.Lock()
	defer s.mu.Unlock()
	last := s.blocks
	var (
		changed []*hubloov1.ModuleState
		errs    []error
	)
	for _, b := range r.registry.Blocks() {
		if !in.Knows(b.Requires()...) {
			continue
		}
		var view *hubloov1.View
		if in.Has(b.Requires()...) {
			computed, err := b.Compute(ctx, in)
			if err != nil {
				errs = append(errs, fmt.Errorf("compute %s: %w", b.ID(), err))
				continue
			}
			view = computed
		}
		previous := last[b.ID()]
		if !previous.unsure && proto.Equal(previous.view, view) {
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
		last[b.ID()] = shown{view: view, version: state.GetVersion(), order: state.GetOrder()}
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

func (r *runner) States(sessionID string) []*hubloov1.ModuleState {
	r.mu.Lock()
	s := r.sessions[sessionID]
	r.mu.Unlock()
	if s == nil {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	var states []*hubloov1.ModuleState
	for moduleID, b := range s.blocks {
		if b.view == nil {
			continue
		}
		states = append(states, &hubloov1.ModuleState{
			ModuleId: moduleID, SessionId: sessionID, Version: b.version, View: b.view, Order: b.order,
		})
	}
	slices.SortFunc(states, func(a, b *hubloov1.ModuleState) int {
		return cmp.Or(cmp.Compare(a.GetOrder(), b.GetOrder()), strings.Compare(a.GetModuleId(), b.GetModuleId()))
	})
	return states
}

func (r *runner) Forget(sessionID string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.sessions, sessionID)
}
