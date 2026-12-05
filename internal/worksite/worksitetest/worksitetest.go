// Package worksitetest is the contract every worksite.Provider passes, and the one every
// worksite.Activity passes.
package worksitetest

import (
	"os"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/worksite"
)

// Harness is a provider under test and the folders it serves.
type Harness struct {
	// Provider is the provider under test.
	Provider worksite.Provider
	// Folder returns a new folder the provider serves, as a user chooses it for a session.
	Folder func(t *testing.T) string
}

// Run checks that the providers open returns give, give again and let go of sites the way every
// provider must.
func Run(t *testing.T, open func(t *testing.T) Harness) {
	t.Helper()
	tests := map[string]func(*testing.T, Harness){
		"a new session gets a site":            opened,
		"two sessions get a site each":         twoSessions,
		"a site is given again":                reopened,
		"a site let go is given again":         reopenedAfterRelease,
		"a duplicate gets a site of its own":   branched,
		"a site let go twice":                  releasedTwice,
		"a duplicate of a site let go":         branchedAfterRelease,
		"a site keeps the provider that gives": providerNamed,
		"a folder it serves is offered":        offered,
	}
	for name, test := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			test(t, open(t))
		})
	}
}

func open(t *testing.T, h Harness, name, folder string) worksite.Site {
	t.Helper()
	site, err := h.Provider.Open(t.Context(), worksite.Request{Name: name, Folder: folder})
	require.NoError(t, err)
	requireDir(t, site.Dir)
	return site
}

func requireDir(t *testing.T, dir string) {
	t.Helper()
	info, err := os.Stat(dir)
	require.NoError(t, err, "the folder of the site")
	require.True(t, info.IsDir(), "the folder of the site is a folder")
}

func opened(t *testing.T, h Harness) {
	folder := h.Folder(t)

	site := open(t, h, "ses-one", folder)

	assert.Equal(t, h.Provider.Name(), site.Provider)
	if site.Provider == "" {
		assert.Equal(t, folder, site.Dir, "the folder of the session is its site")
		assert.Empty(t, site.Name)
	} else {
		assert.NotEmpty(t, site.Name, "a site of a provider has a name")
		assert.NotEqual(t, folder, site.Dir, "a site of a provider is a folder of its own")
	}
}

func twoSessions(t *testing.T, h Harness) {
	folder := h.Folder(t)

	first := open(t, h, "ses-one", folder)
	second := open(t, h, "ses-two", folder)

	if first.Provider == "" {
		assert.Equal(t, first.Dir, second.Dir, "both work in the folder")
		return
	}
	assert.NotEqual(t, first.Name, second.Name)
	assert.NotEqual(t, first.Dir, second.Dir, "each works in a folder of its own")
}

func reopened(t *testing.T, h Harness) {
	req := worksite.Request{Name: "ses-one", Folder: h.Folder(t)}
	site := open(t, h, req.Name, req.Folder)

	again, err := h.Provider.Reopen(t.Context(), site, req)

	require.NoError(t, err)
	assert.Equal(t, site.Name, again.Name)
	assert.Equal(t, site.Dir, again.Dir, "the same folder while the site is there")
	assert.False(t, again.Renewed)
}

func reopenedAfterRelease(t *testing.T, h Harness) {
	req := worksite.Request{Name: "ses-one", Folder: h.Folder(t)}
	site := open(t, h, req.Name, req.Folder)
	released, err := h.Provider.Release(t.Context(), site, false)
	require.NoError(t, err)

	again, err := h.Provider.Reopen(t.Context(), released, req)

	require.NoError(t, err)
	assert.Equal(t, site.Name, again.Name)
	assert.Equal(t, site.Provider, again.Provider)
	requireDir(t, again.Dir)
}

func branched(t *testing.T, h Harness) {
	folder := h.Folder(t)
	source := open(t, h, "ses-one", folder)

	duplicate, err := h.Provider.Branch(t.Context(), source, worksite.Request{Name: "ses-two", Folder: folder})

	require.NoError(t, err)
	requireDir(t, duplicate.Dir)
	assert.Equal(t, source.Provider, duplicate.Provider)
	if source.Provider != "" {
		assert.NotEqual(t, source.Name, duplicate.Name)
		assert.NotEqual(t, source.Dir, duplicate.Dir)
		assert.NotEqual(t, source.Branch, duplicate.Branch, "a branch of its own")
	}
}

func releasedTwice(t *testing.T, h Harness) {
	site := open(t, h, "ses-one", h.Folder(t))

	_, err := h.Provider.Release(t.Context(), site, false)
	require.NoError(t, err)
	_, err = h.Provider.Release(t.Context(), site, false)

	assert.NoError(t, err, "a site already gone is no error")
}

func branchedAfterRelease(t *testing.T, h Harness) {
	folder := h.Folder(t)
	source := open(t, h, "ses-one", folder)
	released, err := h.Provider.Release(t.Context(), source, false)
	require.NoError(t, err)

	duplicate, err := h.Provider.Branch(t.Context(), released, worksite.Request{Name: "ses-two", Folder: folder})

	require.NoError(t, err)
	requireDir(t, duplicate.Dir)
}

func providerNamed(t *testing.T, h Harness) {
	folder := h.Folder(t)
	site := open(t, h, "ses-one", folder)

	duplicate, err := h.Provider.Branch(t.Context(), site, worksite.Request{Name: "ses-two", Folder: folder})
	require.NoError(t, err)
	again, err := h.Provider.Reopen(t.Context(), site, worksite.Request{Name: "ses-one", Folder: folder})
	require.NoError(t, err)

	for _, s := range []worksite.Site{site, duplicate, again} {
		assert.Equal(t, h.Provider.Name(), s.Provider)
	}
}

func offered(t *testing.T, h Harness) {
	offer, err := h.Provider.Offer(t.Context(), h.Folder(t))

	if h.Provider.Name() == "" {
		require.ErrorIs(t, err, worksite.ErrNotServed, "the folder itself is no worksite to offer")
		return
	}
	require.NoError(t, err)
	assert.Equal(t, h.Provider.Name(), offer.Provider, "named as the sites it gives")
	assert.NotEmpty(t, offer.Title)
}
