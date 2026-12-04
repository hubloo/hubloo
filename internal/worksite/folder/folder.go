// Package folder is the provider of the folder of a session itself: the agent works in the folder
// its user chose, as when no other provider serves it.
package folder

import (
	"context"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/worksite"
)

// Module provides the folder provider to the Sites.
var Module = fx.Module("worksite.folder", fx.Provide(worksite.AsFolder(New)))

type folder struct{}

// New returns the provider of the folder of a session: every site is the folder its user chose,
// and nothing is ever prepared nor let go.
func New() worksite.Provider {
	return folder{}
}

func (folder) Name() string { return "" }

func (folder) Status(context.Context) worksite.Status {
	return worksite.Status{Available: true}
}

func (folder) Open(_ context.Context, req worksite.Request) (worksite.Site, error) {
	return worksite.Site{Dir: req.Folder}, nil
}

func (folder) Reopen(_ context.Context, _ worksite.Site, req worksite.Request) (worksite.Site, error) {
	return worksite.Site{Dir: req.Folder}, nil
}

func (folder) Branch(_ context.Context, _ worksite.Site, req worksite.Request) (worksite.Site, error) {
	return worksite.Site{Dir: req.Folder}, nil
}

func (folder) Release(_ context.Context, site worksite.Site, _ bool) (worksite.Site, error) {
	return site, nil
}
