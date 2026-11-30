package builtin

import (
	"context"
	"fmt"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

// limitsVisible is how many limits show before the list folds.
const limitsVisible = 5

// limitTones color the bar of a limit close to stopping the agent; the others keep the accent.
var limitTones = map[module.LimitLevel]hubloov1.Tone{
	module.LimitNear:    hubloov1.Tone_TONE_WARNING,
	module.LimitReached: hubloov1.Tone_TONE_DANGER,
}

type limitsBlock struct{}

// NewLimits returns the block of the limits of the subscription, one thin bar per limit as the
// executor names them; absent without a subscription.
func NewLimits() module.Block {
	return limitsBlock{}
}

func (limitsBlock) ID() string   { return "limits" }
func (limitsBlock) Order() int32 { return orderLimits }
func (limitsBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityLimits}
}

func (limitsBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Limits == nil {
		return nil, nil
	}
	limits, err := in.Limits.Limits(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the limits: %w", err)
	}
	if len(limits.Items) == 0 {
		return nil, nil
	}
	rows := make([]*hubloov1.View, 0, len(limits.Items))
	for _, l := range limits.Items {
		rows = append(rows, view.ProgressRow(&hubloov1.ProgressRow{
			Label: l.Name, Fraction: clamp(l.Fraction), Tone: limitTones[l.Level],
		}))
	}
	return view.Section("Limites", resetLabel(limits.Reset), view.Fold(limitsVisible, moreLabel, rows)...), nil
}
