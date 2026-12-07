// Package summary is the card of the tool complete_session: what the session did. The tool itself
// lives in agenttools/builtin; this element enriches it with the card.
package summary

import "go.uber.org/fx"

// Module provides the summary card of complete_session; it is empty until the element is built.
var Module = fx.Module("card-summary")
