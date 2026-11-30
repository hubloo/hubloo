package history

import (
	"go.uber.org/fx"
)

// Module provides the Importer of the Source into the Sink, closed when the service stops, and
// the Publisher of the events of the imports on the bus.
var Module = fx.Module("history",
	fx.Provide(NewMemoryImporter, PublishOnBus),
	fx.Invoke(closeOnStop),
)

// closeOnStop closes the importer when the service stops, which waits for the imports under way.
func closeOnStop(lc fx.Lifecycle, importer Importer) {
	lc.Append(fx.StopHook(importer.Close))
}
