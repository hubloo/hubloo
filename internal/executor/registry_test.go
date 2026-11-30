package executor_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/executor"
)

type kind string

func (k kind) Kind() string { return string(k) }

func (k kind) NewSessionID() (string, error) { return "", nil }

func (kind) Start(context.Context, executor.Spec) (executor.Run, error) { return nil, nil }

func TestRegistryFindsTheExecutorOfAKind(t *testing.T) {
	registry := executor.NewRegistry([]executor.Executor{kind("claude_code"), kind("codex")})

	got, err := registry.Get("codex")

	require.NoError(t, err)
	assert.Equal(t, "codex", got.Kind())
}

func TestRegistryRefusesAnUnknownKind(t *testing.T) {
	_, err := executor.NewRegistry(nil).Get("nope")

	require.ErrorIs(t, err, executor.ErrUnknownKind)
	assert.EqualError(t, err, `EXECUTOR_UNKNOWN_KIND: "nope"`)
}

func TestModuleCollectsTheExecutorsOfTheGroup(t *testing.T) {
	var registry executor.Registry
	app := fxtest.New(t,
		executor.Module,
		fx.Provide(fx.Annotate(func() executor.Executor { return kind("claude_code") },
			fx.ResultTags(`group:"executors"`))),
		fx.Populate(&registry),
	)
	app.RequireStart().RequireStop()

	got, err := registry.Get("claude_code")

	require.NoError(t, err)
	assert.Equal(t, "claude_code", got.Kind())
}
