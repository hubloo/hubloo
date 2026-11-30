package builtin

import (
	"context"
	"fmt"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

type contextBlock struct{}

// NewContext returns the block of the context window: one line, its bar and percentage, then how
// long the session has worked.
func NewContext() module.Block {
	return contextBlock{}
}

func (contextBlock) ID() string   { return "context" }
func (contextBlock) Order() int32 { return orderContext }
func (contextBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityContext}
}

func (contextBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Usage == nil {
		return nil, nil
	}
	usage, err := in.Usage.Usage(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the usage: %w", err)
	}
	var children []*hubloov1.View
	if usage.ContextFraction > 0 {
		children = append(children, view.ProgressRow(&hubloov1.ProgressRow{Label: "Contexte", Fraction: clamp(usage.ContextFraction)}))
	}
	if value, unit, ok := durationParts(usage.Duration); ok {
		children = append(children, view.Tile(&hubloov1.Tile{Label: "Durée", Value: value, Unit: unit}))
	}
	if len(children) == 0 {
		return nil, nil
	}
	return view.HStack(true, children...), nil
}
