package colony

import (
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/worksite"
)

// Module provides the provider of the environments of Colony to the Sites, reaching Colony through
// its public client.
var Module = fx.Module("worksite.colony",
	fx.Supply(Connect(ConnectClient)),
	fx.Provide(worksite.AsProvider(NewProvider)),
)
