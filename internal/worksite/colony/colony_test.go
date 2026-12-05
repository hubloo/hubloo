package colony_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/worksite/colony"
	"github.com/hubloo/hubloo/internal/worksite/worksitetest"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

func TestContract(t *testing.T) {
	t.Parallel()
	worksitetest.Run(t, func(t *testing.T) worksitetest.Harness {
		s := newSetup(t)
		return worksitetest.Harness{
			Provider: s.provider,
			Folder:   func(t *testing.T) string { return repository(t).Dir },
		}
	})
}

func TestName(t *testing.T) {
	t.Parallel()
	assert.Equal(t, colony.Name, newSetup(t).provider.Name())
}

func TestStatusOfAColonyFound(t *testing.T) {
	t.Parallel()
	bin := fakeBin(t)
	r := repository(t)
	provider := colony.New(
		system.New(), environ{"PATH=" + bin}, gitcli.New(zerolog.Nop()), newFakeColony(t).connect,
		config.Config{HomeDir: workspacetest.Dir(t)}, zerolog.Nop(),
	)

	status := provider.Status(t.Context())

	assert.Equal(t, tool.Status{
		Name: colony.Name, Title: colony.Title, Installed: true, Version: "v0.1.0", Path: filepath.Join(bin, "colony"),
	}, status)
	assert.True(t, status.Usable())
	site, err := provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})
	require.NoError(t, err)
	assert.Equal(t, instructions, site.Instructions, "what colony agents prints")
}

func TestStatusWhenColonyTellsTheAgentsNothing(t *testing.T) {
	t.Parallel()
	bin := workspacetest.Dir(t)
	require.NoError(t, os.WriteFile(filepath.Join(bin, "colony"), []byte("#!/bin/sh\nexit 3\n"), 0o700)) //nolint:gosec // an executable of the test
	provider := colony.New(
		system.New(), environ{"PATH=" + bin}, gitcli.New(zerolog.Nop()), newFakeColony(t).connect,
		config.Config{HomeDir: workspacetest.Dir(t)}, zerolog.Nop(),
	)

	site, err := provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})

	require.NoError(t, err, "the guard still tells the agent what to run instead")
	assert.Empty(t, site.Instructions)
}

func TestStatusWithoutColony(t *testing.T) {
	t.Parallel()
	provider := colony.New(
		system.New(), environ{"PATH=" + workspacetest.Dir(t)}, gitcli.New(zerolog.Nop()), newFakeColony(t).connect,
		config.Config{HomeDir: workspacetest.Dir(t)}, zerolog.Nop(),
	)

	status := provider.Status(t.Context())

	assert.Equal(t, colony.Name, status.Name)
	assert.False(t, status.Installed)
	assert.Empty(t, status.Problem, "a tool not installed has no problem")
	assert.Contains(t, status.Reason, "go install")
}

func TestStatusFindsColonyWhereGoInstallPutsIt(t *testing.T) {
	t.Parallel()
	for name, place := range map[string]func(t *testing.T) (environ, string, string){
		"GOBIN": func(t *testing.T) (environ, string, string) {
			bin := fakeBin(t)
			return environ{"GOBIN=" + bin}, workspacetest.Dir(t), bin
		},
		"GOPATH": func(t *testing.T) (environ, string, string) {
			gopath := workspacetest.Dir(t)
			require.NoError(t, os.Mkdir(filepath.Join(gopath, "bin"), 0o750))
			writeColony(t, filepath.Join(gopath, "bin"), "")
			return environ{"GOPATH=" + gopath}, workspacetest.Dir(t), filepath.Join(gopath, "bin")
		},
		"the home folder": func(t *testing.T) (environ, string, string) {
			home := workspacetest.Dir(t)
			require.NoError(t, os.MkdirAll(filepath.Join(home, "go", "bin"), 0o750))
			writeColony(t, filepath.Join(home, "go", "bin"), "")
			return environ{"PATH=relative/bin"}, home, filepath.Join(home, "go", "bin")
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			env, home, bin := place(t)
			provider := colony.New(system.New(), env, gitcli.New(zerolog.Nop()), newFakeColony(t).connect,
				config.Config{HomeDir: home}, zerolog.Nop())

			status := provider.Status(t.Context())

			assert.True(t, status.Usable(), status.Reason)
			assert.Equal(t, filepath.Join(bin, "colony"), status.Path)
		})
	}
}

func TestStatusOfAnIncompatibleColony(t *testing.T) {
	t.Parallel()
	for name, change := range map[string]func(f *fakeColony){
		"refused by the client": func(f *fakeColony) {
			f.version = colony.Version{Version: "v9.0.0", APIs: []string{"v2"}}
			f.versionErr = colony.ErrIncompatibleAPI
		},
		"an API not spoken": func(f *fakeColony) { f.version = colony.Version{Version: "v9.0.0", APIs: []string{"v2"}} },
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := newSetup(t)
			s.fake.set(change)

			status := s.colony.Status(t.Context())

			assert.True(t, status.Installed)
			assert.Equal(t, tool.ProblemIncompatible, status.Problem)
			assert.Equal(t, "v9.0.0", status.Version)
			assert.Equal(t, "colony v9.0.0 serves the API v2, and hubloo speaks v1: update the older of the two", status.Reason)
		})
	}
}

func TestStatusOfAColonyWithoutEnvironments(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.version.Environments = false })

	status := s.colony.Status(t.Context())

	assert.True(t, status.Installed)
	assert.Equal(t, tool.ProblemOutdated, status.Problem)
	assert.Equal(t, "colony v0.1.0 gives no environments yet: update it", status.Reason)
}

func TestStatusOfAnUnreachableColony(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.versionErr = colony.ErrUnreachable })

	status := s.colony.Status(t.Context())

	assert.True(t, status.Installed)
	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Contains(t, status.Reason, "does not answer")
}

func TestStatusOfAColonyThatCannotBeReached(t *testing.T) {
	t.Parallel()
	provider := colony.New(
		system.New(), environ{"PATH=" + fakeBin(t)}, gitcli.New(zerolog.Nop()),
		func(string, []string) (colony.Service, error) { return nil, errSomething },
		config.Config{HomeDir: workspacetest.Dir(t)}, zerolog.Nop(),
	)

	status := provider.Status(t.Context())

	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Contains(t, status.Reason, "SOMETHING_FAILED")
}

func TestStatusIsKeptWhileTheExecutableIsTheSame(t *testing.T) {
	t.Parallel()
	s := newSetup(t)

	s.colony.Status(t.Context())
	s.colony.Status(t.Context())
	versions, _ := s.fake.calls()
	assert.Equal(t, 1, versions, "a colony found usable is asked once")

	writeColony(t, s.bin, "a newer colony, one byte longer")
	s.colony.Status(t.Context())
	versions, _ = s.fake.calls()
	assert.Equal(t, 2, versions, "a colony that changed is asked again")
}

func TestStatusOfAnUnusableColonyIsLookedAtAgainLater(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.versionErr = colony.ErrUnreachable })
	s.colony.Status(t.Context())

	s.fake.set(func(f *fakeColony) { f.versionErr = nil })
	assert.False(t, s.colony.Status(t.Context()).Usable(), "within the wait, the last look holds")
	s.clock.advance(colony.DefaultRetryAfter)

	assert.True(t, s.colony.Status(t.Context()).Usable())
}

func TestAFailureThatSaysColonyWentAwayLooksAgain(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)
	site, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})
	require.NoError(t, err)

	s.fake.set(func(f *fakeColony) { f.failNext["Environment"] = colony.ErrUnreachable })
	_, err = s.provider.Reopen(t.Context(), site, worksite.Request{Name: "ses-one", Folder: r.Dir})
	require.ErrorIs(t, err, colony.ErrUnreachable)
	s.colony.Status(t.Context())

	versions, _ := s.fake.calls()
	assert.Equal(t, 2, versions)
}

func TestStatusStopsWaitingForTheLookOfAnother(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	entered, release := make(chan struct{}), make(chan struct{})
	s.fake.set(func(f *fakeColony) {
		f.hold = func(context.Context) {
			close(entered)
			<-release
		}
	})
	looking := make(chan tool.Status)
	go func() { looking <- s.colony.Status(context.Background()) }()
	<-entered
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	status := s.colony.Status(ctx)

	assert.True(t, status.Installed)
	assert.Equal(t, tool.ProblemUnreachable, status.Problem, "a colony still being looked at does not answer in time")
	s.fake.set(func(f *fakeColony) { f.hold = nil })
	close(release)
	assert.True(t, (<-looking).Usable(), "the look of the other ends as it would have")
	assert.True(t, s.colony.Status(ctx).Usable(), "then the last look answers at once")
}

func TestAStatusGivenUpLetsTheServiceGoEvenWhenItAnswered(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	ctx, cancel := context.WithCancel(t.Context())
	s.fake.set(func(f *fakeColony) { f.hold = func(context.Context) { cancel() } })

	status := s.colony.Status(ctx)

	assert.Equal(t, tool.ProblemUnreachable, status.Problem)
	assert.Equal(t, 1, s.fake.closed(), "no connection is left behind")
	s.fake.set(func(f *fakeColony) { f.hold = nil })
	assert.True(t, s.colony.Status(t.Context()).Usable(), "the look given up was not kept")
}

func TestOpen(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)

	site, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses_01ABC", Folder: r.Dir})

	require.NoError(t, err)
	assert.Equal(t, colony.Name, site.Provider)
	assert.Equal(t, "ses-01abc", site.Name, "a name Colony takes in a folder and a branch")
	assert.Equal(t, "acme/shop", site.Repository)
	assert.Equal(t, "colony/ses-01abc", site.Branch, "a new branch of its own, named by Colony")
	assert.Equal(t, instructions, site.Instructions)
	_, created := s.fake.calls()
	require.Len(t, created, 1)
	assert.Equal(t, colony.NewEnvironment{Name: "ses-01abc", Repository: "acme/shop"},
		created[0], "from the default branch of the origin")
	s.fake.set(func(f *fakeColony) {
		assert.Equal(t, map[string]string{"git@github.com:acme/shop.git": "acme/shop"}, f.repositories,
			"Colony clones from the origin as the folder names it")
	})
}

func TestOpenInASubfolder(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)
	r.Commit("apps/web/index.ts", "1\n", "web")
	s.fake.set(func(f *fakeColony) { f.layout = []string{"apps/web"} })

	site, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: filepath.Join(r.Dir, "apps", "web")})

	require.NoError(t, err)
	assert.Equal(t, "web", filepath.Base(site.Dir), "the same folder of the repository")
	assert.Equal(t, "apps", filepath.Base(filepath.Dir(site.Dir)))

	s.fake.set(func(f *fakeColony) { f.layout = nil })
	other, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-two", Folder: filepath.Join(r.Dir, "apps", "web")})
	require.NoError(t, err)
	assert.Equal(t, "ses-two", filepath.Base(other.Dir), "the root of a worktree that lacks the folder")
}

func TestOpenAFolderNotServed(t *testing.T) {
	t.Parallel()
	without := workspacetest.NewRepo(t)
	without.Commit("README.md", "hi\n", "start")
	without.Git("remote", "add", "origin", "git@github.com:acme/shop.git")
	for name, folder := range map[string]func(t *testing.T) string{
		"a folder outside git":           workspacetest.Dir,
		"a repository without the file":  func(*testing.T) string { return without.Dir },
		"a folder that does not exist":   func(t *testing.T) string { return filepath.Join(workspacetest.Dir(t), "gone") },
		"a colony.yaml that is a folder": folderNamedLikeTheFile,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := newSetup(t)

			_, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: folder(t)})

			require.ErrorIs(t, err, worksite.ErrNotServed)
			versions, _ := s.fake.calls()
			assert.Zero(t, versions, "Colony is not even looked for")
		})
	}
}

func folderNamedLikeTheFile(t *testing.T) string {
	t.Helper()
	r := workspacetest.NewRepo(t)
	r.Commit(colony.File+"/x", "1\n", "start")
	return r.Dir
}

func TestOpenWhileColonyIsNotUsable(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.versionErr = colony.ErrIncompatibleAPI })

	_, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})

	require.ErrorIs(t, err, worksite.ErrNotServed, "the session works in its folder, as without Colony")
	assert.Contains(t, err.Error(), "update the older of the two")
}

func TestOpenARepositoryWithoutOrigin(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := workspacetest.NewRepo(t)
	r.Commit(colony.File, "version: 1\n", "start")

	_, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})

	require.ErrorIs(t, err, colony.ErrNoOrigin)
	assert.NotErrorIs(t, err, worksite.ErrNotServed, "the folder was meant for Colony: the session is told")
}

func TestOpenARepositoryWithoutOriginOnAMacWithoutColony(t *testing.T) {
	t.Parallel()
	provider := colony.New(
		system.New(), environ{"PATH=" + workspacetest.Dir(t)}, gitcli.New(zerolog.Nop()), newFakeColony(t).connect,
		config.Config{HomeDir: workspacetest.Dir(t)}, zerolog.Nop(),
	)
	r := workspacetest.NewRepo(t)
	r.Commit(colony.File, "version: 1\n", "start")

	_, err := provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})

	require.ErrorIs(t, err, worksite.ErrNotServed, "without Colony, the session works in its folder as it always did")
	assert.NotErrorIs(t, err, colony.ErrNoOrigin)
}

func TestTheClientOfAColonyNoLongerUsedIsLetGo(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.versionErr = colony.ErrUnreachable })
	s.colony.Status(t.Context())
	assert.Equal(t, 1, s.fake.closed(), "a colony found unusable")

	s.fake.set(func(f *fakeColony) { f.versionErr = nil })
	writeColony(t, s.bin, "changed, so that it is looked at again")
	require.True(t, s.colony.Status(t.Context()).Usable())
	assert.Equal(t, 1, s.fake.closed(), "the unusable look it replaces let go of its client already")

	writeColony(t, s.bin, "changed once more, so that it is looked at again")
	require.True(t, s.colony.Status(t.Context()).Usable())
	assert.Equal(t, 2, s.fake.closed(), "the usable look it replaces")

	site, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})
	require.NoError(t, err)
	s.fake.set(func(f *fakeColony) { f.failNext["Environment"] = colony.ErrUnreachable })
	_, err = s.provider.Release(t.Context(), site, false)
	require.ErrorIs(t, err, colony.ErrUnreachable)
	assert.Equal(t, 3, s.fake.closed(), "the look a failure forgets")
}

func TestOpenARepositoryWhoseOriginHasNoColonyFile(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.noFile["acme/shop"] = true })

	_, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})

	require.ErrorIs(t, err, colony.ErrNoColonyFile)
	assert.NotErrorIs(t, err, worksite.ErrNotServed)
}

func TestOffer(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)
	r.Git("update-ref", "refs/remotes/origin/trunk", "HEAD")
	r.Git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")

	offer, err := s.provider.Offer(t.Context(), r.Dir)

	require.NoError(t, err)
	assert.Equal(t, worksite.Offer{Provider: colony.Name, Title: colony.Title, Base: "trunk"}, offer,
		"the default branch of the origin, as the folder knows it")
	versions, created := s.fake.calls()
	assert.Equal(t, 1, versions, "Colony is only looked at")
	assert.Empty(t, created, "an offer prepares nothing")
	s.fake.set(func(f *fakeColony) { assert.Empty(t, f.repositories, "nor clones anything") })
}

func TestOfferWithoutTheDefaultBranchOfTheOrigin(t *testing.T) {
	t.Parallel()
	s := newSetup(t)

	offer, err := s.provider.Offer(t.Context(), repository(t).Dir)

	require.NoError(t, err)
	assert.Empty(t, offer.Base, "a remote added by hand and never fetched")
}

func TestOfferAFolderNotServed(t *testing.T) {
	t.Parallel()
	without := workspacetest.NewRepo(t)
	without.Commit("README.md", "hi\n", "start")
	without.Git("remote", "add", "origin", "git@github.com:acme/shop.git")
	for name, folder := range map[string]func(t *testing.T) string{
		"a folder outside git":           workspacetest.Dir,
		"a repository without the file":  func(*testing.T) string { return without.Dir },
		"a folder that does not exist":   func(t *testing.T) string { return filepath.Join(workspacetest.Dir(t), "gone") },
		"a colony.yaml that is a folder": folderNamedLikeTheFile,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := newSetup(t)

			_, err := s.provider.Offer(t.Context(), folder(t))

			require.ErrorIs(t, err, worksite.ErrNotServed)
			versions, _ := s.fake.calls()
			assert.Zero(t, versions, "Colony is not even looked for")
		})
	}
}

func TestOfferWhileColonyIsNotUsable(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.versionErr = colony.ErrIncompatibleAPI })

	_, err := s.provider.Offer(t.Context(), repository(t).Dir)

	require.ErrorIs(t, err, worksite.ErrNotServed)
}

func TestOfferARepositoryWithoutOrigin(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := workspacetest.NewRepo(t)
	r.Commit(colony.File, "version: 1\n", "start")

	_, err := s.provider.Offer(t.Context(), r.Dir)

	require.ErrorIs(t, err, worksite.ErrNotServed, "Open would decline the folder: no environment is offered")
	require.ErrorIs(t, err, colony.ErrNoOrigin)
}

func TestOpenWhenTheCloneFails(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	s.fake.set(func(f *fakeColony) { f.failNext["AddRepository"] = errSomething })

	_, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})

	require.ErrorIs(t, err, errSomething)
}

func TestReopenAnEnvironmentGoneOnItsBranch(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	req := worksite.Request{Name: "ses-one", Folder: repository(t).Dir}
	site, err := s.provider.Open(t.Context(), req)
	require.NoError(t, err)
	s.fake.set(func(f *fakeColony) {
		delete(f.envs, site.Name)
		f.branches["acme/shop/"+site.Branch] = true
		f.created = nil
	})

	again, err := s.provider.Reopen(t.Context(), site, req)

	require.NoError(t, err)
	assert.False(t, again.Renewed)
	assert.Equal(t, site.Branch, again.Branch)
	_, created := s.fake.calls()
	assert.Equal(t, []colony.NewEnvironment{{Name: site.Name, Repository: "acme/shop", Branch: site.Branch}}, created,
		"made again on the branch it had, as the origin has it")
}

func TestReopenAnEnvironmentGoneWithItsBranch(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	req := worksite.Request{Name: "ses-one", Folder: repository(t).Dir}
	site, err := s.provider.Open(t.Context(), req)
	require.NoError(t, err)
	s.fake.set(func(f *fakeColony) {
		delete(f.envs, site.Name)
		delete(f.branches, "acme/shop/"+site.Branch)
	})

	again, err := s.provider.Reopen(t.Context(), site, req)

	require.NoError(t, err)
	assert.True(t, again.Renewed, "the session is told it starts anew")
	assert.Equal(t, site.Branch, again.Branch, "a new branch of the same name, from the default branch")
}

func TestReopenASiteWithoutBranch(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	req := worksite.Request{Name: "ses-one", Folder: repository(t).Dir}
	site, err := s.provider.Open(t.Context(), req)
	require.NoError(t, err)
	s.fake.set(func(f *fakeColony) { delete(f.envs, site.Name) })
	site.Branch = ""

	again, err := s.provider.Reopen(t.Context(), site, req)

	require.NoError(t, err)
	assert.Equal(t, "colony/ses-one", again.Branch, "a new branch, from the default branch")
	assert.False(t, again.Renewed, "it had no branch to lose")
}

func TestReopenFailures(t *testing.T) {
	t.Parallel()
	for name, fail := range map[string]func(f *fakeColony, site worksite.Site){
		"Colony cannot be used": func(f *fakeColony, _ worksite.Site) { f.versionErr = colony.ErrIncompatibleAPI },
		"Colony fails to find it": func(f *fakeColony, _ worksite.Site) {
			f.failNext["Environment"] = errSomething
		},
		"Colony fails to make it again": func(f *fakeColony, site worksite.Site) {
			delete(f.envs, site.Name)
			f.failNext["CreateEnvironment"] = errSomething
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := newSetup(t)
			req := worksite.Request{Name: "ses-one", Folder: repository(t).Dir}
			site, err := s.provider.Open(t.Context(), req)
			require.NoError(t, err)
			s.fake.set(func(f *fakeColony) { fail(f, site) })
			s.clock.advance(colony.DefaultRetryAfter)
			writeColony(t, s.bin, "changed, so that it is looked at again")

			_, err = s.provider.Reopen(t.Context(), site, req)

			assert.Error(t, err)
		})
	}
}

func TestBranch(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)
	source, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})
	require.NoError(t, err)

	duplicate, err := s.provider.Branch(t.Context(), source, worksite.Request{Name: "ses-two", Folder: r.Dir})

	require.NoError(t, err)
	assert.Equal(t, "colony/ses-two", duplicate.Branch)
	assert.True(t, duplicate.FromSource, "its commits not pushed included")
	_, created := s.fake.calls()
	assert.Equal(t, colony.NewEnvironment{Name: "ses-two", Repository: "acme/shop", From: "ses-one"},
		created[len(created)-1], "from the last commit of the environment of the source")
}

func TestBranchOfASourceLetGo(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)
	source, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})
	require.NoError(t, err)
	released, err := s.provider.Release(t.Context(), source, false)
	require.NoError(t, err)
	s.fake.set(func(f *fakeColony) { f.created = nil })

	duplicate, err := s.provider.Branch(t.Context(), released, worksite.Request{Name: "ses-two", Folder: r.Dir})

	require.NoError(t, err)
	assert.False(t, duplicate.FromSource)
	_, created := s.fake.calls()
	assert.Equal(t, []colony.NewEnvironment{
		{Name: "ses-two", Repository: "acme/shop", From: "ses-one"},
		{Name: "ses-two", Repository: "acme/shop", Base: source.Branch},
	}, created, "then from the branch of the source, as the origin has it")
}

func TestBranchOfASourceGoneNeverPushed(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)
	source, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})
	require.NoError(t, err)
	s.fake.set(func(f *fakeColony) {
		delete(f.envs, source.Name)
		f.created = nil
	})

	_, err = s.provider.Branch(t.Context(), source, worksite.Request{Name: "ses-two", Folder: r.Dir})

	require.NoError(t, err)
	_, created := s.fake.calls()
	assert.Equal(t, []colony.NewEnvironment{
		{Name: "ses-two", Repository: "acme/shop", From: "ses-one"},
		{Name: "ses-two", Repository: "acme/shop", Base: source.Branch},
		{Name: "ses-two", Repository: "acme/shop"},
	}, created, "then from the default branch")
}

func TestBranchFailures(t *testing.T) {
	t.Parallel()
	for name, fail := range map[string]func(f *fakeColony){
		"Colony cannot be used": func(f *fakeColony) { f.versionErr = colony.ErrIncompatibleAPI },
		"Colony fails":          func(f *fakeColony) { f.failNext["CreateEnvironment"] = errSomething },
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := newSetup(t)
			r := repository(t)
			source, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: r.Dir})
			require.NoError(t, err)
			s.fake.set(fail)
			writeColony(t, s.bin, "changed, so that it is looked at again")

			_, err = s.provider.Branch(t.Context(), source, worksite.Request{Name: "ses-two", Folder: r.Dir})

			assert.Error(t, err)
		})
	}
}

func TestReleaseKeepsWorkNotSaved(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		mark func(f *fakeColony, name string)
		err  error
	}{
		"not pushed":    {func(f *fakeColony, name string) { f.unpushed[name] = true }, worksite.ErrUnpushedWork},
		"not committed": {func(f *fakeColony, name string) { f.uncommitted[name] = true }, worksite.ErrUncommittedWork},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := newSetup(t)
			site, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})
			require.NoError(t, err)
			s.fake.set(func(f *fakeColony) { tc.mark(f, site.Name) })

			_, err = s.provider.Release(t.Context(), site, false)
			require.ErrorIs(t, err, tc.err)
			assert.DirExists(t, site.Dir, "the environment is kept")

			_, err = s.provider.Release(t.Context(), site, true)
			require.NoError(t, err)
			assert.NoDirExists(t, site.Dir, "discarded on demand")
		})
	}
}

func TestReleaseKeepsTheBranchTheAgentLeft(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	site, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})
	require.NoError(t, err)
	s.fake.set(func(f *fakeColony) {
		env := f.envs[site.Name]
		env.Branch = "feat/login"
		f.envs[site.Name] = env
	})

	released, err := s.provider.Release(t.Context(), site, false)

	require.NoError(t, err)
	assert.Equal(t, "feat/login", released.Branch)
}

func TestReleaseFailures(t *testing.T) {
	t.Parallel()
	for name, tc := range map[string]struct {
		fail func(f *fakeColony)
		err  error
	}{
		"Colony cannot be used":         {func(f *fakeColony) { f.versionErr = colony.ErrIncompatibleAPI }, worksite.ErrNotServed},
		"Colony fails to find it":       {func(f *fakeColony) { f.failNext["Environment"] = errSomething }, errSomething},
		"Colony fails to remove it":     {func(f *fakeColony) { f.failNext["RemoveEnvironment"] = errSomething }, errSomething},
		"gone while it is being let go": {func(f *fakeColony) { f.failNext["RemoveEnvironment"] = colony.ErrEnvironmentNotFound }, nil},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := newSetup(t)
			site, err := s.provider.Open(t.Context(), worksite.Request{Name: "ses-one", Folder: repository(t).Dir})
			require.NoError(t, err)
			s.fake.set(tc.fail)
			writeColony(t, s.bin, "changed, so that it is looked at again")

			_, err = s.provider.Release(t.Context(), site, false)

			if tc.err == nil {
				assert.NoError(t, err)
				return
			}
			assert.ErrorIs(t, err, tc.err)
		})
	}
}

func TestEnvironmentNames(t *testing.T) {
	t.Parallel()
	s := newSetup(t)
	r := repository(t)
	for name, want := range map[string]string{
		"Ses_01KBZ":                   "ses-01kbz",
		"--odd  name!!":               "odd-name",
		"ses_" + long('a', 70):        "ses-" + long('a', 59),
		"ses_" + long('b', 58) + "_x": "ses-" + long('b', 58),
	} {
		site, err := s.provider.Open(t.Context(), worksite.Request{Name: name, Folder: r.Dir})
		require.NoError(t, err, name)
		assert.Equal(t, want, site.Name, name)
	}
}

func long(r rune, n int) string {
	out := make([]rune, n)
	for i := range out {
		out[i] = r
	}
	return string(out)
}
