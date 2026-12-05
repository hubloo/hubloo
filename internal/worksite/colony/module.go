package colony

import (
	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// Module provides Colony, reached through its public client, to the Sites as the provider of its
// environments, as the worksite.Activity of those environments, closed when the process stops, and
// to the Tools as a tool of the machine.
var Module = fx.Module("worksite.colony",
	fx.Supply(Connect(ConnectClient)),
	fx.Provide(
		fx.Private,
		func(
			lc fx.Lifecycle, sys system.System, env userenv.Environment, git workspace.GitRepository, connect Connect,
			cfg config.Config, log zerolog.Logger,
		) Colony {
			c := New(sys, env, git, connect, cfg, log)
			lc.Append(fx.StopHook(c.Close))
			return c
		},
	),
	fx.Provide(
		worksite.AsProvider(func(c Colony) Colony { return c }),
		fx.Annotate(func(c Colony) Colony { return c }, fx.As(new(worksite.Activity))),
		tool.AsTool(func(c Colony) Colony { return c }),
	),
)
