package inspector_test

import (
	"context"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/worksite"
)

// inEnvironment is a session working in /work, in the environment of Colony name, as changed.
func inEnvironment(sessionID, name string, change func(w *hubloov1.Worksite)) *hubloov1.Session {
	w := &hubloov1.Worksite{
		Provider: "colony", Name: name, Repository: "acme/shop", Dir: "/colony/envs/" + name, Branch: "hubloo/" + name,
	}
	if change != nil {
		change(w)
	}
	return &hubloov1.Session{Id: sessionID, Cwd: "/work", Worksite: w}
}

func TestTheWorksiteOfASessionShowsAtOnce(t *testing.T) {
	t.Parallel()
	e := newEnv(t)

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))

	shown := e.shown(t, ses, "worksite")
	assert.Contains(t, shown, `title:"Colony"`)
	assert.Contains(t, shown, `text:"ses-one"`)
	assert.Contains(t, shown, `text:"hubloo/ses-one"`)
	assert.Equal(t, map[string]int{"ses-one": 1}, e.activity.watching())
}

func TestWhatRunsInTheWorksiteShows(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))

	e.activity.run("ses-one",
		worksite.Run{ID: "r1", Command: "test", Since: epoch.Add(-2 * time.Minute)},
		worksite.Run{ID: "r2", Command: "lint", Waiting: true, Place: 2},
	)

	shown := e.shown(t, ses, "worksite")
	assert.Contains(t, shown, `text:"test" mono:true trailing_value:"2 min" status:STATUS_KIND_RUNNING`)
	assert.Contains(t, shown, `text:"lint" mono:true trailing_value:"#2" status:STATUS_KIND_PENDING`)
}

func TestASessionHearsOnlyOfItsWorksite(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment("ses_2", "ses-two", nil)))
	before := e.module(t, "ses_2", "worksite").GetVersion()

	e.activity.run("ses-one", worksite.Run{ID: "r1", Command: "test"})
	e.activity.run("ses-gone", worksite.Run{ID: "r2", Command: "test"})

	assert.Contains(t, e.shown(t, ses, "worksite"), `text:"test"`)
	assert.Equal(t, before, e.module(t, "ses_2", "worksite").GetVersion())
	assert.NotContains(t, e.shown(t, "ses_2", "worksite"), `text:"test"`)
}

func TestAWorksiteLetGoIsNeitherWatchedNorShown(t *testing.T) {
	t.Parallel()
	e := newEnv(t)

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", func(w *hubloov1.Worksite) {
		w.Released = true
	})))

	assert.Empty(t, e.activity.watching())
	assert.Empty(t, e.shown(t, ses, "worksite"))
}

func TestAWorksiteOfAnotherProviderShowsWithoutItsActivity(t *testing.T) {
	t.Parallel()
	e := newEnv(t)

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "box-1", func(w *hubloov1.Worksite) {
		w.Provider = "sandbox"
	})))

	assert.Empty(t, e.activity.watching())
	assert.Contains(t, e.shown(t, ses, "worksite"), `title:"Sandbox"`)
}

func TestFollowingAgainTakesTheWorksiteButKeepsTheFolder(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	e.follow(t, ses, nil)
	assert.Empty(t, e.shown(t, ses, "worksite"))

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))
	assert.Equal(t, map[string]int{"ses-one": 1}, e.activity.watching())
	assert.Contains(t, e.shown(t, ses, "worksite"), `text:"ses-one"`)

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-renewed", nil)))
	assert.Equal(t, map[string]int{"ses-renewed": 1}, e.activity.watching())

	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-renewed", func(w *hubloov1.Worksite) {
		w.Kept = "UNPUSHED_WORK"
	})))
	assert.Contains(t, e.shown(t, ses, "worksite"), "Gardé :commits non poussés")
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-renewed", func(w *hubloov1.Worksite) {
		w.Released = true
	})))
	assert.Empty(t, e.activity.watching())
	assert.Empty(t, e.shown(t, ses, "worksite"), "a worksite let go leaves the inspector")

	assert.Equal(t, 1, e.tracker.tracks)
	assert.Equal(t, map[string]string{ses: "/work"}, e.tracker.tracked, "the git state stays where the agent works")
}

func TestUnfollowingLetsTheActivityGo(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment("ses_2", "ses-one", nil)))
	assert.Equal(t, map[string]int{"ses-one": 2}, e.activity.watching())

	e.inspector.Unfollow(ses)
	e.inspector.Unfollow(ses)
	assert.Equal(t, map[string]int{"ses-one": 1}, e.activity.watching())
	e.inspector.Unfollow("ses_2")

	assert.Empty(t, e.activity.watching())
}

// discards records the sessions OnDiscard is called for, and answers err.
type discards struct {
	mu       sync.Mutex
	sessions []string
	err      error
}

func (d *discards) discard(_ context.Context, userID, sessionID string) error {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.sessions = append(d.sessions, userID+"/"+sessionID)
	return d.err
}

func TestDiscardingAWorksiteKeptGoesToOnDiscard(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	d := &discards{}
	e.inspector.OnDiscard(d.discard)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", func(w *hubloov1.Worksite) {
		w.Kept = "UNCOMMITTED_WORK"
	})))
	assert.Contains(t, e.shown(t, ses, "worksite"), "Gardé :modifications non commitées")
	assert.Contains(t, e.shown(t, ses, "worksite"), `action_id:"discard"`)

	require.NoError(t, e.inspector.Action(t.Context(), e.owner, ses, "worksite", "discard"))

	assert.Equal(t, []string{e.owner + "/" + ses}, d.sessions)
	d.err = errBoom
	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, ses, "worksite", "discard"), errBoom)
}

func TestAWorksiteInUseIsNeverDiscarded(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	d := &discards{}
	e.inspector.OnDiscard(d.discard)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))

	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, ses, "worksite", "discard"), module.ErrActionNotFound)
	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, "ses_other", "worksite", "discard"), module.ErrModuleNotFound,
		"a session not followed has no worksite")
	e.follow(t, "ses_2", nil)
	require.ErrorIs(t, e.inspector.Action(t.Context(), e.owner, "ses_2", "worksite", "discard"), module.ErrModuleNotFound,
		"a session in its folder has no worksite")

	assert.Empty(t, d.sessions)
}

func TestNoActivityIsTakenOnceClosed(t *testing.T) {
	t.Parallel()
	e := newEnv(t)
	require.NoError(t, e.inspector.Follow(t.Context(), e.owner, inEnvironment(ses, "ses-one", nil)))
	e.activity.mu.Lock()
	fn := e.activity.fn
	e.activity.mu.Unlock()
	before := len(e.journal(t))

	e.inspector.Close()
	e.activity.run("ses-one", worksite.Run{ID: "r1", Command: "test"})
	fn("ses-one")

	assert.Len(t, e.journal(t), before)
	e.activity.mu.Lock()
	defer e.activity.mu.Unlock()
	assert.Nil(t, e.activity.fn, "unsubscribed")
}
