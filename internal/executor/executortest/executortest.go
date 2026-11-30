// Package executortest is the contract every Run passes in the capabilities it has: ModelLister,
// CommandLister, Rewinder and Forker.
package executortest

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Run runs the contract against the runs start returns, each new and running. A capability the
// run lacks is skipped.
func Run(t *testing.T, start func(t *testing.T) executor.Run) {
	t.Helper()

	t.Run("refuses a rewind without a message or a mode, and a fork without a message", func(t *testing.T) {
		run := start(t)
		defer stop(t, run)

		if rewinder, ok := run.(executor.Rewinder); ok {
			_, err := rewinder.Rewind(t.Context(), "", hubloov1.RewindMode_REWIND_MODE_CODE)
			require.ErrorIs(t, err, executor.ErrRefused)
			_, err = rewinder.Rewind(t.Context(), "m1", hubloov1.RewindMode_REWIND_MODE_UNSPECIFIED)
			require.ErrorIs(t, err, executor.ErrRefused)
		}
		if forker, ok := run.(executor.Forker); ok {
			_, err := forker.Fork(t.Context(), "")
			require.ErrorIs(t, err, executor.ErrRefused)
		}
	})

	t.Run("returns the error of a context already done", func(t *testing.T) {
		run := start(t)
		defer stop(t, run)
		ctx, cancel := context.WithCancel(t.Context())
		cancel()

		for name, err := range calls(ctx, run) {
			assert.ErrorIs(t, err, context.Canceled, name)
		}
	})

	t.Run("returns ErrStopped once stopped", func(t *testing.T) {
		run := start(t)
		stop(t, run)

		for name, err := range calls(t.Context(), run) {
			assert.ErrorIs(t, err, executor.ErrStopped, name)
		}
	})
}

// calls calls each capability run has, with a request it would take, and returns their errors by
// capability.
func calls(ctx context.Context, run executor.Run) map[string]error {
	errs := map[string]error{}
	if lister, ok := run.(executor.ModelLister); ok {
		_, errs["Models"] = lister.Models(ctx)
	}
	if lister, ok := run.(executor.CommandLister); ok {
		_, errs["Commands"] = lister.Commands(ctx)
	}
	if rewinder, ok := run.(executor.Rewinder); ok {
		_, errs["Rewind"] = rewinder.Rewind(ctx, "m1", hubloov1.RewindMode_REWIND_MODE_CONVERSATION_AND_CODE)
	}
	if forker, ok := run.(executor.Forker); ok {
		_, errs["Fork"] = forker.Fork(ctx, "m1")
	}
	return errs
}

// stop stops run and reads its updates until they end.
func stop(t *testing.T, run executor.Run) {
	t.Helper()
	require.NoError(t, run.Stop(t.Context()))
	for range run.Updates() { //nolint:revive // drained on purpose
	}
}
