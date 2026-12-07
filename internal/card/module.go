package card

import "go.uber.org/fx"

// Module provides the Waits the tools of the cards and the session service share.
var Module = fx.Module("card", fx.Provide(NewWaits))
