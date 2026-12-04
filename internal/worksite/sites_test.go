package worksite_test

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/worksite/folder"
)

var errSomething = errors.New("SOMETHING_FAILED")

// provider is a provider of a test: each call answers what its field says.
type provider struct {
	name   string
	status worksite.Status
	site   worksite.Site
	err    error
	// releaseErr fails Release, which answers the site it is given.
	releaseErr error
}

func (p *provider) Name() string                           { return p.name }
func (p *provider) Status(context.Context) worksite.Status { return p.status }

func (p *provider) Open(context.Context, worksite.Request) (worksite.Site, error) {
	return p.site, p.err
}

func (p *provider) Reopen(context.Context, worksite.Site, worksite.Request) (worksite.Site, error) {
	return p.site, p.err
}

func (p *provider) Branch(context.Context, worksite.Site, worksite.Request) (worksite.Site, error) {
	return p.site, p.err
}

func (p *provider) Release(_ context.Context, site worksite.Site, _ bool) (worksite.Site, error) {
	site.Branch = "released"
	return site, p.releaseErr
}

var (
	req       = worksite.Request{Name: "ses-one", Folder: "/work/shop"}
	inFolder  = worksite.Site{Dir: "/work/shop"}
	colonySet = worksite.Site{Provider: "colony", Name: "ses-one", Dir: "/colony/envs/ses-one"}
)

func TestOpenTheSiteOfTheProviderThatServes(t *testing.T) {
	sites := worksite.NewSites(folder.New(), []worksite.Provider{&provider{name: "colony", site: colonySet}})

	placed, err := sites.Open(t.Context(), req)

	require.NoError(t, err)
	assert.Equal(t, worksite.Placed{Site: colonySet}, placed)
}

func TestOpenTheFolderWhenNoProviderServes(t *testing.T) {
	sites := worksite.NewSites(folder.New(), []worksite.Provider{
		&provider{name: "colony", err: worksite.ErrNotServed},
	})

	placed, err := sites.Open(t.Context(), req)

	require.NoError(t, err)
	assert.Equal(t, worksite.Placed{Site: inFolder}, placed, "nothing to say")
}

func TestOpenTheFolderWhenTheProviderFails(t *testing.T) {
	next := &provider{name: "other", site: worksite.Site{Provider: "other"}}
	sites := worksite.NewSites(folder.New(), []worksite.Provider{&provider{name: "colony", err: errSomething}, next})

	placed, err := sites.Open(t.Context(), req)

	require.NoError(t, err)
	assert.Equal(t, inFolder, placed.Site, "no other provider takes a folder meant for the first")
	require.ErrorIs(t, placed.Declined, errSomething)
	assert.Contains(t, placed.Declined.Error(), "colony")
}

func TestOpenGivesUpWithItsCaller(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	sites := worksite.NewSites(folder.New(), []worksite.Provider{&provider{name: "colony", err: context.Canceled}})

	_, err := sites.Open(ctx, req)

	assert.ErrorIs(t, err, context.Canceled)
}

func TestReopenAndBranch(t *testing.T) {
	for name, call := range map[string]func(worksite.Sites, context.Context, worksite.Site) (worksite.Placed, error){
		"reopen": func(s worksite.Sites, ctx context.Context, site worksite.Site) (worksite.Placed, error) {
			return s.Reopen(ctx, site, req)
		},
		"branch": func(s worksite.Sites, ctx context.Context, site worksite.Site) (worksite.Placed, error) {
			return s.Branch(ctx, site, req)
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			served := worksite.NewSites(folder.New(), []worksite.Provider{&provider{name: "colony", site: colonySet}})
			placed, err := call(served, t.Context(), colonySet)
			require.NoError(t, err)
			assert.Equal(t, worksite.Placed{Site: colonySet}, placed, "through the provider of the site")

			placed, err = call(served, t.Context(), inFolder)
			require.NoError(t, err)
			assert.Equal(t, worksite.Placed{Site: inFolder}, placed, "the folder of a session that works in it")

			failing := worksite.NewSites(folder.New(), []worksite.Provider{&provider{name: "colony", err: errSomething}})
			placed, err = call(failing, t.Context(), colonySet)
			require.NoError(t, err)
			assert.Equal(t, inFolder, placed.Site, "the folder when the provider fails")
			require.ErrorIs(t, placed.Declined, errSomething)

			missing := worksite.NewSites(folder.New(), nil)
			placed, err = call(missing, t.Context(), colonySet)
			require.NoError(t, err)
			assert.Equal(t, inFolder, placed.Site, "the folder when the provider is gone")
			require.ErrorIs(t, placed.Declined, worksite.ErrUnknownProvider)

			ctx, cancel := context.WithCancel(t.Context())
			cancel()
			_, err = call(failing, ctx, colonySet)
			assert.ErrorIs(t, err, context.Canceled)
		})
	}
}

func TestReopenTheFolderFailing(t *testing.T) {
	sites := worksite.NewSites(&provider{err: errSomething}, nil)

	_, err := sites.Reopen(t.Context(), inFolder, req)
	require.ErrorIs(t, err, errSomething)
	_, err = sites.Open(t.Context(), req)
	assert.ErrorIs(t, err, errSomething)
}

func TestRelease(t *testing.T) {
	sites := worksite.NewSites(folder.New(), []worksite.Provider{
		&provider{name: "colony"}, &provider{name: "failing", releaseErr: worksite.ErrUnpushedWork},
	})

	released, err := sites.Release(t.Context(), colonySet, false)
	require.NoError(t, err)
	assert.Equal(t, "released", released.Branch, "the site as its provider let it go")

	released, err = sites.Release(t.Context(), inFolder, false)
	require.NoError(t, err)
	assert.Equal(t, inFolder, released)

	_, err = sites.Release(t.Context(), worksite.Site{Provider: "failing", Name: "x"}, false)
	require.ErrorIs(t, err, worksite.ErrUnpushedWork)

	_, err = sites.Release(t.Context(), worksite.Site{Provider: "gone", Name: "x"}, false)
	assert.ErrorIs(t, err, worksite.ErrUnknownProvider)
}

func TestStatuses(t *testing.T) {
	status := worksite.Status{Provider: "colony", Code: "COLONY_NOT_FOUND"}
	sites := worksite.NewSites(folder.New(), []worksite.Provider{&provider{name: "colony", status: status}})

	assert.Equal(t, []worksite.Status{status}, sites.Statuses(t.Context()), "the folder is always there")
}
