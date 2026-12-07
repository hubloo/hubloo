package remember

import (
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/tool"
)

// Module provides the remember of the machine, as the CLI the service runs for its users and as a
// tool of the machine.
var Module = fx.Module("remember",
	fx.Provide(New),
	fx.Provide(tool.AsTool(func(c CLI) CLI { return c })),
)
