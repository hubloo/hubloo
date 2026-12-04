package worksite

import (
	"context"
	"errors"
	"fmt"

	"go.uber.org/fx"
)

// Module provides the Sites of the service, from the folder provider named worksite.folder and the
// providers of the group worksites, such as Colony.
var Module = fx.Module("worksite", fx.Provide(
	fx.Annotate(NewSites, fx.ParamTags(`name:"worksite.folder"`, `group:"worksites"`)),
))

// AsFolder annotates the constructor of the folder provider so that Fx gives it to the Sites.
func AsFolder(constructor any) any {
	return fx.Annotate(constructor, fx.As(new(Provider)), fx.ResultTags(`name:"worksite.folder"`))
}

// AsProvider annotates the constructor of a provider so that Fx adds it to the Sites.
func AsProvider(constructor any) any {
	return fx.Annotate(constructor, fx.As(new(Provider)), fx.ResultTags(`group:"worksites"`))
}

type sites struct {
	folder Provider
	// providers are tried in order for a new session; the folder is not among them.
	providers []Provider
}

// NewSites returns the Sites that give a new session the site of the first of providers that serves
// its folder, else the site of folder, the provider of the folder of the session itself, which
// serves every folder.
func NewSites(folder Provider, providers []Provider) Sites {
	return &sites{folder: folder, providers: providers}
}

func (s *sites) Open(ctx context.Context, req Request) (Placed, error) {
	var declined error
	for _, p := range s.providers {
		site, err := p.Open(ctx, req)
		if err == nil {
			return Placed{Site: site}, nil
		}
		if ctxErr := ctx.Err(); ctxErr != nil {
			return Placed{}, fmt.Errorf("open a site with %s: %w", p.Name(), ctxErr)
		}
		if !errors.Is(err, ErrNotServed) {
			// The provider meant to serve the folder and failed: the session is told why it works
			// in its folder, and no other provider takes over a folder that was meant for it.
			declined = fmt.Errorf("%s: %w", p.Name(), err)
			break
		}
	}
	return s.inFolder(ctx, req, declined)
}

func (s *sites) Reopen(ctx context.Context, site Site, req Request) (Placed, error) {
	return s.through(ctx, site.Provider, req, func(p Provider) (Site, error) { return p.Reopen(ctx, site, req) })
}

func (s *sites) Branch(ctx context.Context, source Site, req Request) (Placed, error) {
	return s.through(ctx, source.Provider, req, func(p Provider) (Site, error) { return p.Branch(ctx, source, req) })
}

// through asks the provider named provider for a site, and gives the folder of req when that
// provider is missing or fails, saying why.
func (s *sites) through(ctx context.Context, provider string, req Request, ask func(Provider) (Site, error)) (Placed, error) {
	p, err := s.provider(provider)
	if err != nil {
		return s.inFolder(ctx, req, err)
	}
	site, err := ask(p)
	if err == nil {
		return Placed{Site: site}, nil
	}
	if ctxErr := ctx.Err(); ctxErr != nil {
		return Placed{}, fmt.Errorf("ask %s for a site: %w", p.Name(), ctxErr)
	}
	if p == s.folder {
		return Placed{}, fmt.Errorf("give the folder: %w", err)
	}
	return s.inFolder(ctx, req, fmt.Errorf("%s: %w", p.Name(), err))
}

// inFolder gives the folder of req, saying why when declined is not nil.
func (s *sites) inFolder(ctx context.Context, req Request, declined error) (Placed, error) {
	site, err := s.folder.Open(ctx, req)
	if err != nil {
		return Placed{}, fmt.Errorf("give the folder: %w", err)
	}
	return Placed{Site: site, Declined: declined}, nil
}

func (s *sites) Release(ctx context.Context, site Site, discard bool) (Site, error) {
	p, err := s.provider(site.Provider)
	if err != nil {
		return site, err
	}
	released, err := p.Release(ctx, site, discard)
	if err != nil {
		return released, fmt.Errorf("release the site with %s: %w", p.Name(), err)
	}
	return released, nil
}

func (s *sites) Statuses(ctx context.Context) []Status {
	statuses := make([]Status, 0, len(s.providers))
	for _, p := range s.providers {
		statuses = append(statuses, p.Status(ctx))
	}
	return statuses
}

// provider returns the provider named name: the folder for none.
func (s *sites) provider(name string) (Provider, error) {
	if name == "" {
		return s.folder, nil
	}
	for _, p := range s.providers {
		if p.Name() == name {
			return p, nil
		}
	}
	return nil, fmt.Errorf("provider %q: %w", name, ErrUnknownProvider)
}
