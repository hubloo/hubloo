package remember

import (
	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/keystore"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// Module provides the remember of the machine, as the CLI the service runs for its users and as a
// tool of the machine, and the Plugger of the sessions of its users, warmed for the default user as
// the service starts and closed when it stops, tuned by the PluggerOptions it supplies, their
// defaults, which a test may decorate.
var Module = fx.Module("remember",
	fx.Provide(New),
	fx.Provide(tool.AsTool(func(c CLI) CLI { return c })),
	fx.Supply(PluggerOptions{}),
	fx.Provide(func(
		lc fx.Lifecycle, c CLI, sys system.System, keys keystore.KeyStore, users user.UserRepository,
		log zerolog.Logger, opts PluggerOptions,
	) Plugger {
		p := NewPluggerWithOptions(c, sys, keys, log, opts)
		lc.Append(fx.StartStopHook(func() { p.Warm(users) }, p.Close))
		return p
	}),
)
