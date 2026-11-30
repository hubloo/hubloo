package executor

import (
	"fmt"

	"go.uber.org/fx"
)

// Module provides the Registry of the executors the implementations contribute to the
// "executors" group.
var Module = fx.Module("executor",
	fx.Provide(fx.Annotate(NewRegistry, fx.ParamTags(`group:"executors"`))),
)

// Registry finds the executor of a kind of agent.
type Registry interface {
	// Get returns the executor of kind, or ErrUnknownKind.
	Get(kind string) (Executor, error)
}

type registry struct {
	executors map[string]Executor
}

// NewRegistry returns the registry of executors; the last one of a kind wins.
func NewRegistry(executors []Executor) Registry {
	byKind := make(map[string]Executor, len(executors))
	for _, e := range executors {
		byKind[e.Kind()] = e
	}
	return &registry{executors: byKind}
}

func (r *registry) Get(kind string) (Executor, error) {
	e, ok := r.executors[kind]
	if !ok {
		return nil, fmt.Errorf("%w: %q", ErrUnknownKind, kind)
	}
	return e, nil
}
