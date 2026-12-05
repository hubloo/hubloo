package sessionservice_test

import (
	"context"
	"errors"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/worksite"
)

// inColony are sites of an environment of Colony for every session that asks.
func inColony(t *testing.T) *fakeSites {
	t.Helper()
	dir := t.TempDir()
	sites := newFakeSites()
	sites.open = func(req worksite.Request) (worksite.Placed, error) {
		return worksite.Placed{Site: worksite.Site{
			Provider: "colony", Name: "env-" + req.Name, Repository: "acme/shop", Dir: dir + "/" + req.Name,
			Branch: "hubloo/" + req.Name, Instructions: "Run the tests with colony test.",
		}}, nil
	}
	sites.reopen = func(site worksite.Site, _ worksite.Request) (worksite.Placed, error) {
		site.Instructions = "Run the tests with colony test."
		return worksite.Placed{Site: site}, nil
	}
	sites.branch = func(source worksite.Site, req worksite.Request) (worksite.Placed, error) {
		return worksite.Placed{Site: worksite.Site{
			Provider: "colony", Name: "env-" + req.Name, Repository: source.Repository, Dir: dir + "/" + req.Name,
			Branch: "hubloo/" + req.Name,
		}}, nil
	}
	return sites
}

// worksiteNotices returns the notices of the conversation of a session.
func worksiteNotices(t *testing.T, e *env, sessionID string) []*hubloov1.Notice {
	t.Helper()
	items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: sessionID})
	require.NoError(t, err)
	var out []*hubloov1.Notice
	for _, it := range items.GetItems() {
		if it.GetNotice() != nil {
			out = append(out, it.GetNotice())
		}
	}
	return out
}

func TestANewSessionWorksInTheWorksiteOfItsFolder(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)

	s, _ := e.create(t)

	spec := e.exec.spec(0)
	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	want := &hubloov1.Worksite{
		Provider: "colony", Name: "env-" + s.GetId(), Repository: "acme/shop", Dir: spec.Cwd,
		Branch: "hubloo/" + s.GetId(),
	}
	assert.Equal(t, want.String(), stored.GetWorksite().String())
	assert.Equal(t, work, stored.GetCwd(), "the session stays listed under the folder its user chose")
	assert.Equal(t, "env-"+s.GetId(), spec.Worksite.Name, "the executor plugs in what the provider asks")
	assert.Equal(t, "Run the tests with colony test.", spec.SystemPromptAppend)
	opened, _, _ := sites.calls()
	assert.Equal(t, []worksite.Request{{Name: s.GetId(), Folder: work}}, opened)
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, want.String(), got.GetWorksite().String(), "the app is told where the agent works")
	assert.Empty(t, worksiteNotices(t, e, s.GetId()))
}

// createChoosing creates a session whose user chose where its agent works.
func (e *env) createChoosing(t *testing.T, choice string) (*hubloov1.Session, *fakeRun) {
	t.Helper()
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_choosing",
		Settings: &hubloov1.SessionSettings{Model: "opus", Worksite: proto.String(choice)},
	})
	require.NoError(t, err)
	sessionservice.WaitBehind(e.service)
	return s, e.exec.next(t)
}

func TestANewSessionWorksWhereItsUserChose(t *testing.T) {
	sites := newFakeSites()
	e := newEnvWithSites(t, sites)

	s, _ := e.createChoosing(t, "")

	opened, _, _ := sites.calls()
	assert.Equal(t, []worksite.Request{{Name: s.GetId(), Folder: work, Choice: proto.String("")}}, opened,
		"the providers are told the user chose the folder")
	assert.Equal(t, work, e.exec.spec(0).Cwd)
	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, proto.String(""), stored.GetSettings().Worksite, "the choice lasts with the session")
	assert.Nil(t, stored.GetWorksite())
}

func TestADuplicateKeepsWhereItsSourceChoseToWork(t *testing.T) {
	sites := newFakeSites()
	e := newEnvWithSites(t, sites)
	s, run := e.createChoosing(t, "")
	converse(t, e, run)

	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: duplicate.GetId(), Text: "go"}))
	e.exec.next(t)

	opened, _, _ := sites.calls()
	require.Len(t, opened, 2)
	assert.Equal(t, worksite.Request{Name: duplicate.GetId(), Folder: work, Choice: proto.String("")}, opened[1],
		"the copy works in the folder too")
}

// errNoColonyFile is a refusal of a provider, its stable code wrapped in its own words.
var errNoColonyFile = errors.New("NO_COLONY_FILE")

func TestANewSessionWhoseWorksiteIsDeclinedWorksInItsFolderAndSaysWhy(t *testing.T) {
	sites := newFakeSites()
	sites.open = func(req worksite.Request) (worksite.Placed, error) {
		return worksite.Placed{
			Site:     worksite.Site{Dir: req.Folder},
			Declined: fmt.Errorf("colony: create the environment: %w: https://token@example.com/acme/shop", errNoColonyFile),
		}, nil
	}
	e := newEnvWithSites(t, sites)

	s, run := e.create(t)

	assert.Equal(t, work, e.exec.spec(0).Cwd)
	assert.Empty(t, e.exec.spec(0).Worksite.Provider)
	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Nil(t, stored.GetWorksite())
	said := worksiteNotices(t, e, s.GetId())
	require.Len(t, said, 1)
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_DECLINED, said[0].GetKind())
	assert.Equal(t, "NO_COLONY_FILE", said[0].GetCode(), "the stable code of the provider")
	assert.NotContains(t, said[0].GetText(), "token", "never the words of the provider")
	assert.Contains(t, said[0].GetText(), "works in its folder")

	run.exit("done")
	e.session(t, s.GetId(), inState(waiting))
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
	e.exec.next(t)
	opened, _, _ := sites.calls()
	assert.Len(t, opened, 1, "a provider that declined is not asked again for the session")
	assert.Len(t, worksiteNotices(t, e, s.GetId()), 1)
}

func TestAnAgentStartingAgainGetsItsWorksiteAgain(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	first := e.exec.spec(0)
	run.exit("done")
	e.session(t, s.GetId(), inState(waiting))

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
	e.exec.next(t)

	again := e.exec.spec(1)
	assert.Equal(t, first.Cwd, again.Cwd)
	assert.Equal(t, first.Worksite.Name, again.Worksite.Name)
	_, reopened, _ := sites.calls()
	require.NotEmpty(t, reopened)
	assert.Equal(t, first.Worksite.Name, reopened[len(reopened)-1].Name)
}

func TestAWorksiteMadeAnewIsSaid(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	run.exit("done")
	e.session(t, s.GetId(), inState(waiting))
	sites.set(func(f *fakeSites) {
		f.reopen = func(site worksite.Site, _ worksite.Request) (worksite.Placed, error) {
			site.Dir, site.Branch, site.Renewed = site.Dir+"-anew", "hubloo/anew", true
			return worksite.Placed{Site: site}, nil
		}
	})

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
	e.exec.next(t)

	said := worksiteNotices(t, e, s.GetId())
	require.Len(t, said, 1)
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_RENEWED, said[0].GetKind())
	assert.Equal(t, sessionservice.CodeWorksiteRenewed, said[0].GetCode())
	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Equal(t, "hubloo/anew", stored.GetWorksite().GetBranch())
	assert.Equal(t, e.exec.spec(1).Cwd, stored.GetWorksite().GetDir())
}

func TestAWorksiteThatCannotBeGivenAgainIsUsedAsItWasLeft(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	require.NoError(t, os.MkdirAll(e.exec.spec(0).Cwd, 0o750))
	run.exit("done")
	e.session(t, s.GetId(), inState(waiting))
	sites.set(func(f *fakeSites) {
		f.reopen = func(_ worksite.Site, req worksite.Request) (worksite.Placed, error) {
			return worksite.Placed{Site: worksite.Site{Dir: req.Folder}, Declined: fmt.Errorf("colony: %w", errUnreachable)}, nil
		}
	})

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"}))
	e.exec.next(t)

	assert.Equal(t, e.exec.spec(0).Cwd, e.exec.spec(1).Cwd, "never the checkout of the user")
	assert.Equal(t, "env-"+s.GetId(), e.exec.spec(1).Worksite.Name, "the guard still applies")
	said := worksiteNotices(t, e, s.GetId())
	require.Len(t, said, 1)
	assert.Equal(t, "COLONY_UNREACHABLE", said[0].GetCode())
	assert.Contains(t, said[0].GetText(), "as it was left")
}

// errUnreachable is a provider that does not answer.
var errUnreachable = errors.New("COLONY_UNREACHABLE")

func TestAWorksiteThatCannotBeGivenAgainNorFoundFailsTheStart(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	run.exit("done")
	e.session(t, s.GetId(), inState(waiting))
	sites.set(func(f *fakeSites) {
		f.reopen = func(_ worksite.Site, req worksite.Request) (worksite.Placed, error) {
			return worksite.Placed{Site: worksite.Site{Dir: req.Folder}, Declined: errUnreachable}, nil
		}
	})

	// The message stays in the conversation, the failure of the start after it.
	_ = e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"})

	assert.Equal(t, 1, e.exec.count(), "no agent starts in the folder of the user")
	failed := e.session(t, s.GetId(), inState(hubloov1.SessionState_SESSION_STATE_FAILED))
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_UNAVAILABLE, failed.GetFailure().GetKind())
	assert.Equal(t, sessionservice.ErrWorksiteUnavailable.Error(), failed.GetFailure().GetCode())
}

func TestTheFirstCloneIsCutShortByACommandThatTakesTheSessionOver(t *testing.T) {
	for name, take := range map[string]func(e *env, sessionID string) error{
		"archive": func(e *env, sessionID string) error {
			return e.service.Archive(context.Background(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: sessionID})
		},
		"stop": func(e *env, sessionID string) error {
			return e.service.Stop(context.Background(), e.owner, &hubloov1.StopSessionRequest{SessionId: sessionID})
		},
	} {
		t.Run(name, func(t *testing.T) {
			sites := inColony(t)
			sites.openGate, sites.opening = make(chan struct{}), make(chan struct{}, 1)
			e := newEnvWithSites(t, sites)
			s, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{
				Cwd: work, Text: "hello", ClientMessageId: "msg_1",
			})
			require.NoError(t, err)
			<-sites.opening

			short, cancel := context.WithTimeout(t.Context(), 10*time.Millisecond)
			err = e.service.Send(short, e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "more"})
			cancel()
			require.ErrorIs(t, err, sessionservice.ErrUnavailable, "a message waits for the clone as long as it may, never on the lock")

			require.NoError(t, take(e, s.GetId()))
			sessionservice.WaitBehind(e.service)

			assert.Zero(t, e.exec.count(), "no agent starts for a session taken over")
			got := e.session(t, s.GetId(), inState(waiting))
			assert.Nil(t, got.GetWorksite())
			items, err := e.service.ListItems(t.Context(), e.owner, &hubloov1.ListItemsRequest{SessionId: s.GetId()})
			require.NoError(t, err)
			assert.Equal(t, []string{"hello"}, texts(items.GetItems()), "the first message stays, to send again")
		})
	}
}

func TestADeleteCutsTheFirstCloneShort(t *testing.T) {
	sites := inColony(t)
	sites.openGate, sites.opening = make(chan struct{}), make(chan struct{}, 1)
	e := newEnvWithSites(t, sites)
	s, err := e.service.Create(identity.WithLocal(t.Context()), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_1",
	})
	require.NoError(t, err)
	<-sites.opening

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))
	sessionservice.WaitBehind(e.service)

	assert.Zero(t, e.exec.count())
	_, err = e.service.Get(t.Context(), e.owner, s.GetId())
	require.ErrorIs(t, err, session.ErrNotFound)
}

func TestArchiveLetsTheWorksiteGo(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, _ := e.create(t)

	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))
	sessionservice.WaitBehind(e.service)

	_, _, released := sites.calls()
	require.Len(t, released, 1)
	assert.Equal(t, "env-"+s.GetId(), released[0].Name)
	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, stored.GetWorksite().GetReleased())
	assert.Empty(t, stored.GetWorksite().GetKept())
	assert.Equal(t, "feat/env-"+s.GetId(), stored.GetWorksite().GetBranch(), "the branch the agent left")

	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "back"}))
	e.exec.next(t)
	_, reopened, _ := sites.calls()
	assert.Equal(t, "feat/env-"+s.GetId(), reopened[len(reopened)-1].Branch, "made again on its branch")
	stored, err = e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.False(t, stored.GetWorksite().GetReleased(), "held again by the session")
}

func TestArchiveKeepsAWorksiteHoldingWorkNotSaved(t *testing.T) {
	for name, kept := range map[string]error{"not pushed": worksite.ErrUnpushedWork, "not committed": worksite.ErrUncommittedWork} {
		t.Run(name, func(t *testing.T) {
			sites := inColony(t)
			sites.releaseErr = kept
			e := newEnvWithSites(t, sites)
			s, _ := e.create(t)

			require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))
			sessionservice.WaitBehind(e.service)

			stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
			require.NoError(t, err)
			assert.False(t, stored.GetWorksite().GetReleased())
			assert.Equal(t, kept.Error(), stored.GetWorksite().GetKept())
		})
	}
}

func TestArchiveKeepsTheWorksiteWhenItsProviderFails(t *testing.T) {
	sites := inColony(t)
	sites.releaseErr = errors.New("COLONY_UNREACHABLE")
	e := newEnvWithSites(t, sites)
	s, _ := e.create(t)

	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))
	sessionservice.WaitBehind(e.service)

	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.False(t, stored.GetWorksite().GetReleased())
	assert.Empty(t, stored.GetWorksite().GetKept())
}

func TestArchiveOfASessionInItsFolderLetsNothingGo(t *testing.T) {
	sites := newFakeSites()
	e := newEnvWithSites(t, sites)
	s, _ := e.create(t)

	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))
	sessionservice.WaitBehind(e.service)

	_, _, released := sites.calls()
	assert.Empty(t, released)
}

func TestDeleteLetsTheWorksiteGo(t *testing.T) {
	sites := inColony(t)
	sites.releaseErr = worksite.ErrUnpushedWork
	e := newEnvWithSites(t, sites)
	s, _ := e.create(t)

	require.NoError(t, e.service.Delete(t.Context(), e.owner, &hubloov1.DeleteSessionRequest{SessionId: s.GetId()}))
	sessionservice.WaitBehind(e.service)

	_, _, released := sites.calls()
	require.Len(t, released, 1, "a worksite holding work stays with its provider")
	assert.Equal(t, "env-"+s.GetId(), released[0].Name)
	sites.set(func(f *fakeSites) { assert.Equal(t, []bool{false}, f.discarded, "never discarded") })
}

func TestADuplicateGetsAWorksiteOfItsOwn(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	converse(t, e, run)

	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)

	assert.Equal(t, "env-"+duplicate.GetId(), duplicate.GetWorksite().GetName())
	assert.Equal(t, "acme/shop", duplicate.GetWorksite().GetRepository(), "branched from the source")
	said := worksiteNotices(t, e, duplicate.GetId())
	require.Len(t, said, 1, "it does not start from the last commit of its source")
	assert.Equal(t, hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_FROM_ORIGIN, said[0].GetKind())
	e.inspector.mu.Lock()
	followed := e.inspector.followed[duplicate.GetId()]
	e.inspector.mu.Unlock()
	assert.Equal(t, "env-"+duplicate.GetId(), followed.GetWorksite().GetName(), "followed in its worksite")
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: duplicate.GetId(), Text: "go"}))
	e.exec.next(t)
	assert.Equal(t, duplicate.GetWorksite().GetDir(), e.exec.spec(1).Cwd)
	opened, _, _ := sites.calls()
	assert.Len(t, opened, 1, "only the source opened one")
}

func TestADuplicateOfASessionInItsFolderGetsItsSiteAsItStarts(t *testing.T) {
	sites := newFakeSites()
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	converse(t, e, run)
	sites.set(func(f *fakeSites) { f.open = inColony(t).open })

	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)
	assert.Nil(t, duplicate.GetWorksite())
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: duplicate.GetId(), Text: "go"}))
	e.exec.next(t)

	assert.Equal(t, "env-"+duplicate.GetId(), e.exec.spec(1).Worksite.Name, "as a new session does")
}

func TestADuplicateWhoseWorksiteIsDeclinedSaysWhy(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	converse(t, e, run)
	sites.set(func(f *fakeSites) {
		f.branch = func(_ worksite.Site, req worksite.Request) (worksite.Placed, error) {
			return worksite.Placed{Site: worksite.Site{Dir: req.Folder}, Declined: errors.New("colony: COLONY_UNREACHABLE")}, nil
		}
	})

	duplicate, err := e.service.Duplicate(t.Context(), e.owner, &hubloov1.DuplicateSessionRequest{SessionId: s.GetId()})
	require.NoError(t, err)

	assert.Nil(t, duplicate.GetWorksite())
	said := worksiteNotices(t, e, duplicate.GetId())
	require.Len(t, said, 1)
	assert.Equal(t, sessionservice.CodeWorksiteDeclined, said[0].GetCode())
}

func TestAForkGetsAWorksiteOfItsOwn(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	run.forkID = "claude-fork"
	converse(t, e, run)

	forked, err := e.service.Fork(t.Context(), e.owner, &hubloov1.ForkSessionRequest{SessionId: s.GetId(), ClientMessageId: "msg_2"})
	require.NoError(t, err)

	fork := forked.GetSession()
	assert.Equal(t, "env-"+fork.GetId(), fork.GetWorksite().GetName())
	require.NoError(t, e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: fork.GetId(), Text: "go"}))
	e.exec.next(t)
	last := e.exec.spec(e.exec.count() - 1)
	assert.Equal(t, fork.GetWorksite().GetDir(), last.Cwd, "the conversation goes on in the worksite of the fork")
	assert.Equal(t, "claude-fork", last.Resume)
}

func TestTheFilesOfASessionAreThoseOfItsWorksite(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, _ := e.create(t)

	_, err := e.service.SuggestFiles(t.Context(), e.owner, &hubloov1.SuggestFilesRequest{SessionId: s.GetId(), Query: "x"})

	require.NoError(t, err, "a worksite not made on disk has no file to suggest")
}

// archivedKeepingWork is a session in an environment of Colony archived, its environment kept for
// commits not pushed, and followed again for it.
func archivedKeepingWork(t *testing.T, e *env) *hubloov1.Session {
	t.Helper()
	s, _ := e.create(t)
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: s.GetId()}))
	sessionservice.WaitBehind(e.service)
	return s
}

func TestAnArchivedSessionWhoseWorksiteIsKeptIsFollowedToShowIt(t *testing.T) {
	sites := inColony(t)
	sites.keepErr = worksite.ErrUnpushedWork
	e := newEnvWithSites(t, sites)

	s := archivedKeepingWork(t, e)

	followed := e.inspector.session(s.GetId())
	require.NotNil(t, followed, "followed again once the archive kept its worksite")
	assert.Equal(t, worksite.ErrUnpushedWork.Error(), followed.GetWorksite().GetKept())
	assert.True(t, followed.GetArchived())
	assert.Equal(t, "opus", followed.GetSettings().GetModel(), "followed as kept, with its settings")
}

func TestAnArchivedSessionWhoseWorksiteIsLetGoIsNotFollowed(t *testing.T) {
	e := newEnvWithSites(t, inColony(t))

	s := archivedKeepingWork(t, e)

	assert.Nil(t, e.inspector.session(s.GetId()))
}

func TestDiscardingTheWorksiteOfAnArchivedSessionLetsItGoAndStopsFollowingIt(t *testing.T) {
	sites := inColony(t)
	sites.keepErr = worksite.ErrUncommittedWork
	e := newEnvWithSites(t, sites)
	s := archivedKeepingWork(t, e)
	e.inspector.mu.Lock()
	follows := e.inspector.follows
	e.inspector.mu.Unlock()

	require.NoError(t, e.inspector.discardSite(t.Context(), e.owner, s.GetId()))

	sites.set(func(f *fakeSites) { assert.Equal(t, []bool{false, true}, f.discarded, "discarded the second time") })
	stored, err := e.sessions.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.True(t, stored.GetWorksite().GetReleased())
	assert.Empty(t, stored.GetWorksite().GetKept())
	assert.Nil(t, e.inspector.session(s.GetId()), "no longer followed once archived and let go")
	e.inspector.mu.Lock()
	defer e.inspector.mu.Unlock()
	assert.Equal(t, follows+1, e.inspector.follows, "told the worksite went before it stops following")
}

func TestDiscardingTheWorksiteOfASessionBackFromTheArchiveKeepsFollowingIt(t *testing.T) {
	sites := inColony(t)
	sites.keepErr = worksite.ErrUnpushedWork
	e := newEnvWithSites(t, sites)
	s := archivedKeepingWork(t, e)
	require.NoError(t, e.service.Unarchive(t.Context(), e.owner, &hubloov1.UnarchiveSessionRequest{SessionId: s.GetId()}))

	require.NoError(t, e.inspector.discardSite(t.Context(), e.owner, s.GetId()))

	followed := e.inspector.session(s.GetId())
	require.NotNil(t, followed)
	assert.True(t, followed.GetWorksite().GetReleased(), "the inspector knows it went")
}

func TestAWorksiteInUseIsNotDiscarded(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, _ := e.create(t)

	err := e.inspector.discardSite(t.Context(), e.owner, s.GetId())

	require.ErrorIs(t, err, sessionservice.ErrInvalidArgument)
	_, _, released := sites.calls()
	assert.Empty(t, released)
}

func TestDiscardingAWorksiteAlreadyGoneDoesNothing(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	inFolder, _ := e.create(t)
	sites.set(func(f *fakeSites) { f.open = nil })
	released, _ := e.create(t)
	require.NoError(t, e.service.Archive(t.Context(), e.owner, &hubloov1.ArchiveSessionRequest{SessionId: inFolder.GetId()}))
	sessionservice.WaitBehind(e.service)

	require.NoError(t, e.inspector.discardSite(t.Context(), e.owner, inFolder.GetId()), "let go by the archive")
	require.NoError(t, e.inspector.discardSite(t.Context(), e.owner, released.GetId()), "in its folder")
	require.Error(t, e.inspector.discardSite(t.Context(), e.owner, "ses_gone"))

	sites.set(func(f *fakeSites) { assert.Equal(t, []bool{false}, f.discarded, "only the archive let one go") })
}

func TestADiscardTheProviderFailsIsAnError(t *testing.T) {
	sites := inColony(t)
	sites.keepErr = worksite.ErrUnpushedWork
	e := newEnvWithSites(t, sites)
	s := archivedKeepingWork(t, e)
	sites.set(func(f *fakeSites) { f.releaseErr = errors.New("COLONY_UNREACHABLE") })

	err := e.inspector.discardSite(t.Context(), e.owner, s.GetId())

	require.ErrorIs(t, err, sessionservice.ErrWorksiteNotReleased)
	require.ErrorContains(t, err, "COLONY_UNREACHABLE", "its code, never its text")
	assert.NotNil(t, e.inspector.session(s.GetId()), "still shows the work it keeps")
}

func TestResumeFollowsAnArchivedSessionWhoseWorksiteIsKept(t *testing.T) {
	e := newEnvWithSites(t, inColony(t))
	kept := &hubloov1.Session{
		Kind: sessionservice.DefaultKind, Cwd: work, Archived: true,
		Worksite: &hubloov1.Worksite{Provider: "colony", Name: "env-kept", Kept: worksite.ErrUnpushedWork.Error()},
	}
	letGo := &hubloov1.Session{
		Kind: sessionservice.DefaultKind, Cwd: work, Archived: true,
		Worksite: &hubloov1.Worksite{Provider: "colony", Name: "env-gone", Released: true},
	}
	require.NoError(t, e.sessions.Create(t.Context(), e.owner, kept))
	require.NoError(t, e.sessions.Create(t.Context(), e.owner, letGo))

	require.NoError(t, e.service.Resume(t.Context()))
	sessionservice.WaitResumed(e.service)

	assert.NotNil(t, e.inspector.session(kept.GetId()))
	assert.Nil(t, e.inspector.session(letGo.GetId()))
}

func TestTheInspectorIsToldOfTheWorksiteGivenAgain(t *testing.T) {
	sites := inColony(t)
	e := newEnvWithSites(t, sites)
	s, run := e.create(t)
	run.exit("done")
	e.session(t, s.GetId(), inState(waiting))
	sites.set(func(f *fakeSites) {
		f.reopen = func(site worksite.Site, _ worksite.Request) (worksite.Placed, error) {
			site.Dir, site.Branch, site.Renewed = site.Dir+"-anew", "hubloo/anew", true
			return worksite.Placed{Site: site}, nil
		}
	})
	gate := make(chan struct{})
	e.exec.mu.Lock()
	e.exec.startGate = gate
	e.exec.mu.Unlock()

	go func() {
		_ = e.service.Send(t.Context(), e.owner, &hubloov1.SendMessageRequest{SessionId: s.GetId(), Text: "go"})
	}()

	require.Eventually(t, func() bool {
		return e.inspector.session(s.GetId()).GetWorksite().GetBranch() == "hubloo/anew"
	}, waitFor, time.Millisecond, "told before its agent starts")
	close(gate)
	e.exec.next(t)
}
