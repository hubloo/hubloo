package sqlite_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/card"
	cardsqlite "github.com/hubloo/hubloo/internal/card/sqlite"
	"github.com/hubloo/hubloo/internal/event"
	"github.com/hubloo/hubloo/internal/event/eventtest"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/item/itemtest"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/session/sessiontest"
	"github.com/hubloo/hubloo/internal/session/sqlite"
)

// count returns the number of rows a query counts.
func count(t *testing.T, db *sql.DB, query string, args ...any) int {
	t.Helper()
	var n int
	require.NoError(t, db.QueryRowContext(t.Context(), query, args...).Scan(&n))
	return n
}

// indexed tells whether a word is written anywhere in the pages of the search index of the items.
func indexed(t *testing.T, db *sql.DB, word string) bool {
	t.Helper()
	rows, err := db.QueryContext(t.Context(), "SELECT block FROM items_search_data")
	require.NoError(t, err)
	defer func() { _ = rows.Close() }()
	found := false
	for rows.Next() {
		var block []byte
		require.NoError(t, rows.Scan(&block))
		found = found || bytes.Contains(block, []byte(word))
	}
	require.NoError(t, rows.Err())
	return found
}

// toolCall returns an item of a session reading a file.
func toolCall(sessionID, path string) *hubloov1.Item {
	return &hubloov1.Item{SessionId: sessionID, Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
		Name: "Read", InputJson: `{"file_path":"` + path + `"}`,
	}}}
}

func TestADeletedSessionIsHiddenAtOnceAndPurgedInTheBackground(t *testing.T) {
	db, repo, owner := setUp(t)
	items := itemsqlite.New(db, zerolog.Nop())
	parent, child, kept := sessiontest.Full(), sessiontest.Full(), sessiontest.Full()
	parent.Worksite = &hubloov1.Worksite{Provider: "colony", Name: "ses-one", Dir: "/colony/envs/ses-one"}
	require.NoError(t, repo.Create(t.Context(), owner, parent))
	child.ParentSessionId = parent.GetId()
	require.NoError(t, repo.Create(t.Context(), owner, child))
	require.NoError(t, repo.Create(t.Context(), owner, kept))
	for _, sessionID := range []string{parent.GetId(), child.GetId(), kept.GetId()} {
		require.NoError(t, items.Upsert(t.Context(), owner, itemtest.Text(sessionID, "words of "+sessionID)))
		require.NoError(t, items.Upsert(t.Context(), owner, toolCall(sessionID, "/work/"+sessionID+".go")))
	}
	secret := itemtest.Text(child.GetId(), "the zzsecretwordzz of the user")
	require.NoError(t, items.Upsert(t.Context(), owner, secret))
	require.True(t, indexed(t, db, "secretword"))

	deleted, err := repo.Delete(t.Context(), owner, parent.GetId())

	require.NoError(t, err)
	assert.ElementsMatch(t, []string{parent.GetId(), child.GetId()}, deleted)
	_, err = items.Get(t.Context(), owner, secret.GetId())
	require.ErrorIs(t, err, item.ErrNotFound, "an item of a session deleted is gone at once")
	list, err := repo.List(t.Context(), owner, true)
	require.NoError(t, err)
	assert.Len(t, list, 1)
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM sessions WHERE deleted = 1 AND title = '' AND settings = x'' AND worksite IS NULL AND id = ?",
		parent.GetId()), "a session deleted keeps nothing of the user but its items and paths")
	assert.Equal(t, 7, count(t, db, "SELECT count(*) FROM items"), "the purge removes the items")

	changed, err := sqlite.Purge(t.Context(), db, zerolog.Nop())

	require.NoError(t, err)
	assert.Positive(t, changed)
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM sessions"))
	assert.Equal(t, 2, count(t, db, "SELECT count(*) FROM items WHERE session_id = ?", kept.GetId()))
	assert.Equal(t, 2, count(t, db, "SELECT count(*) FROM items"))
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM session_paths"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions WHERE purge = 1"))
	assert.False(t, indexed(t, db, "secretword"), "the search index overwrites what it removes")
	for _, index := range []string{"items_search", "session_paths_search", "sessions_search"} {
		_, err := db.ExecContext(t.Context(), "INSERT INTO "+index+" ("+index+", rank) VALUES ('integrity-check', 1)")
		require.NoError(t, err, index)
	}
	changed, err = sqlite.Purge(t.Context(), db, zerolog.Nop())
	require.NoError(t, err)
	assert.Zero(t, changed)
}

func TestTheItemsAClearHidesArePurgedAndTheNextOnesKept(t *testing.T) {
	db, repo, owner := setUp(t)
	items := itemtest.Text
	store := itemsqlite.New(db, zerolog.Nop())
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	for _, text := range []string{"one", "two", "three"} {
		require.NoError(t, store.Upsert(t.Context(), owner, items(s.GetId(), text)))
	}
	require.NoError(t, store.Upsert(t.Context(), owner, toolCall(s.GetId(), "/work/gone.go")))

	require.NoError(t, store.Clear(t.Context(), owner, s.GetId()))
	next := items(s.GetId(), "four")
	require.NoError(t, store.Upsert(t.Context(), owner, next))
	changed, err := sqlite.Purge(t.Context(), db, zerolog.Nop())

	require.NoError(t, err)
	assert.Positive(t, changed)
	assert.Equal(t, int64(5), next.GetPosition())
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM items"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM session_paths"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM cleared_paths"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions WHERE purge = 1"))
	page, _, err := store.ListPage(t.Context(), owner, s.GetId(), 0, 10)
	require.NoError(t, err)
	require.Len(t, page, 1)
	assert.Equal(t, next.GetId(), page[0].GetId())
}

// deleteWithItems creates a session of n items and deletes it.
func deleteWithItems(t *testing.T, db *sql.DB, repo session.SessionRepository, owner string, n int) {
	t.Helper()
	store := itemsqlite.New(db, zerolog.Nop())
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	for range n {
		require.NoError(t, store.Upsert(t.Context(), owner, itemtest.Text(s.GetId(), "x")))
	}
	_, err := repo.Delete(t.Context(), owner, s.GetId())
	require.NoError(t, err)
}

// batches runs batches of the purge until one changes nothing and returns how many rows each
// changed.
func batches(t *testing.T, batch func() (int64, error)) []int64 {
	t.Helper()
	var changed []int64
	for {
		n, err := batch()
		require.NoError(t, err)
		if n == 0 {
			return changed
		}
		changed = append(changed, n)
	}
}

func TestAPurgeBatchRemovesItsRowsUntilItSpentItsBudget(t *testing.T) {
	db, repo, owner := setUp(t)
	deleteWithItems(t, db, repo, owner, 5)

	changed := batches(t, func() (int64, error) { return sqlite.PurgeBatch(t.Context(), db, 0) })

	assert.Equal(t, []int64{1, 1, 1, 1, 1, 1}, changed, "the items one by one, then the session")
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions"))
}

func TestAPurgeBatchWithinItsBudgetRemovesEverything(t *testing.T) {
	db, repo, owner := setUp(t)
	deleteWithItems(t, db, repo, owner, 100)

	changed := batches(t, func() (int64, error) { return sqlite.PurgeBatch(t.Context(), db, time.Hour) })

	assert.Equal(t, []int64{101}, changed, "the items, then the session, in one batch")
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions"))
}

// steps returns a clock that moves on by step at every reading: the batch reads it as it takes the
// write lock, after each row it removes, and as it lets go of the lock, so every row removed takes
// a step.
func steps(step time.Duration) func() time.Time {
	var mu sync.Mutex
	now := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)
	return func() time.Time {
		mu.Lock()
		defer mu.Unlock()
		now = now.Add(step)
		return now
	}
}

func TestTheBatchesOfThePurgeStopAtTheirBudgetOnHeavyRows(t *testing.T) {
	db, repo, owner := setUp(t)
	deleteWithItems(t, db, repo, owner, 5)
	batch := sqlite.PurgeBatches(db, 200*time.Millisecond, steps(150*time.Millisecond))
	var held []time.Duration

	changed := batches(t, func() (int64, error) {
		n, took, err := batch(t.Context())
		if n > 0 {
			held = append(held, took)
		}
		return n, err
	})

	// The first batch holds the lock 250 ms past its budget, to the end of its last row and through
	// its commit, which the next ones leave out of theirs: they stop at their floor, a quarter of
	// the budget, after a row each.
	assert.Equal(t, []int64{2, 1, 1, 1, 1}, changed, "the items, then the session")
	assert.Equal(t, []time.Duration{
		450 * time.Millisecond, 300 * time.Millisecond, 300 * time.Millisecond, 300 * time.Millisecond, 300 * time.Millisecond,
	}, held)
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions"))
}

func TestThePurgeWarnsOfABatchThatHeldTheLockLong(t *testing.T) {
	db, repo, owner := setUp(t)
	deleteWithItems(t, db, repo, owner, 1)
	var logs bytes.Buffer

	changed, err := sqlite.PurgeWith(t.Context(), db, zerolog.New(&logs), 200*time.Millisecond, 0, steps(600*time.Millisecond))

	require.NoError(t, err)
	assert.Equal(t, int64(2), changed)
	lines := strings.Split(strings.TrimSpace(logs.String()), "\n")
	require.Len(t, lines, 2, "one warning per batch: %s", logs.String())
	for _, line := range lines {
		var entry struct {
			Level string  `json:"level"`
			Held  float64 `json:"held"`
			Rows  int64   `json:"rows"`
		}
		require.NoError(t, json.Unmarshal([]byte(line), &entry))
		assert.Equal(t, "warn", entry.Level)
		assert.InDelta(t, 1200, entry.Held, 0.001, "in milliseconds")
		assert.Equal(t, int64(1), entry.Rows)
	}
}

func TestTheEventsOfADeletedSessionReadDeletedUntilThePurgeErasesThem(t *testing.T) {
	db, repo, owner := setUp(t)
	events := eventsqlite.New(db)
	parent, child, kept := sessiontest.Full(), sessiontest.Full(), sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, parent))
	child.ParentSessionId = parent.GetId()
	require.NoError(t, repo.Create(t.Context(), owner, child))
	require.NoError(t, repo.Create(t.Context(), owner, kept))
	require.NoError(t, itemsqlite.New(db, zerolog.Nop()).Upsert(t.Context(), owner, itemtest.Text(parent.GetId(), "x")))
	gone := map[string]bool{parent.GetId(): true, child.GetId(): true}
	for _, e := range []*hubloov1.Event{
		eventtest.SessionChanged(parent.GetId()), eventtest.ItemChanged(child.GetId(), "itm_1"),
		eventtest.ItemChanged(kept.GetId(), "itm_2"), eventtest.ItemChanged(parent.GetId(), "itm_3"),
		eventtest.SessionChanged(child.GetId()),
	} {
		_, err := events.Append(t.Context(), owner, e)
		require.NoError(t, err)
	}
	before, err := events.After(t.Context(), owner, 0, 0)
	require.NoError(t, err)

	_, err = repo.Delete(t.Context(), owner, parent.GetId())
	require.NoError(t, err)

	assert.Equal(t, 4, count(t, db, "SELECT count(*) FROM events WHERE session_id IN (?, ?)", parent.GetId(), child.GetId()),
		"the deletion leaves the events to the purge")
	for {
		replayed, err := events.After(t.Context(), owner, 0, 0)
		require.NoError(t, err)
		require.Len(t, replayed, len(before))
		for i, e := range replayed {
			assert.Equal(t, before[i].GetSeq(), e.GetSeq())
			assert.True(t, before[i].GetTime().AsTime().Equal(e.GetTime().AsTime()))
			if id := event.SessionID(before[i]); gone[id] {
				eventtest.Equal(t, withSeqAndTime(event.Deleted(id), e), e)
			} else {
				eventtest.Equal(t, before[i], e)
			}
		}
		for id := range gone {
			if count(t, db, "SELECT count(*) FROM events WHERE session_id = ?", id) > 0 {
				assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM sessions WHERE id = ?", id),
					"a session outlives the events that name it")
			}
		}
		changed, err := sqlite.PurgeBatch(t.Context(), db, 0)
		require.NoError(t, err)
		if changed == 0 {
			break
		}
	}

	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM sessions"))
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM events WHERE session_id IS NOT NULL"))
	for id := range gone {
		payload, err := eventsqlite.Payload(event.Deleted(id))
		require.NoError(t, err)
		assert.Equal(t, 2, count(t, db, "SELECT count(*) FROM events WHERE session_id IS NULL AND payload = ?", payload),
			"the events of %s are rewritten", id)
	}
}

// withSeqAndTime returns e with the sequence and time of another event.
func withSeqAndTime(e, of *hubloov1.Event) *hubloov1.Event {
	e.Seq, e.Time = of.GetSeq(), of.GetTime()
	return e
}

func TestThePurgeStopsAtTheFirstFailure(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	require.NoError(t, itemsqlite.New(db, zerolog.Nop()).Upsert(t.Context(), owner, itemtest.Text(s.GetId(), "x")))
	_, err := repo.Delete(t.Context(), owner, s.GetId())
	require.NoError(t, err)
	_, err = db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE DELETE ON items BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)

	_, err = sqlite.Purge(t.Context(), db, zerolog.Nop())
	require.ErrorContains(t, err, "purge the sessions")

	_, err = db.ExecContext(t.Context(), "DROP TRIGGER refuse")
	require.NoError(t, err)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	_, err = sqlite.Purge(ctx, db, zerolog.Nop())
	require.ErrorIs(t, err, context.Canceled)
	require.NoError(t, db.Close())
	_, err = sqlite.Purge(t.Context(), db, zerolog.Nop())
	require.ErrorContains(t, err, "look for sessions to purge")
}

func TestAFailedStepUndoesItsBatch(t *testing.T) {
	for refused, step := range map[string]string{
		"BEFORE DELETE ON items":         "delete an item",
		"BEFORE DELETE ON session_paths": "delete a touched path",
		"BEFORE UPDATE ON events":        "rewrite an event",
		"BEFORE DELETE ON sessions":      "delete the sessions deleted",
	} {
		t.Run(refused, func(t *testing.T) {
			db, repo, owner := setUp(t)
			s := sessiontest.Full()
			require.NoError(t, repo.Create(t.Context(), owner, s))
			require.NoError(t, itemsqlite.New(db, zerolog.Nop()).Upsert(t.Context(), owner, toolCall(s.GetId(), "/work/a.go")))
			_, err := eventsqlite.New(db).Append(t.Context(), owner, eventtest.SessionChanged(s.GetId()))
			require.NoError(t, err)
			_, err = repo.Delete(t.Context(), owner, s.GetId())
			require.NoError(t, err)
			_, err = db.ExecContext(t.Context(), "CREATE TRIGGER refuse "+refused+" BEGIN SELECT RAISE(ABORT, 'refused'); END")
			require.NoError(t, err)

			// A budget no batch reaches runs every step in the one batch the failure undoes.
			_, err = sqlite.PurgeBatch(t.Context(), db, time.Hour)

			require.ErrorContains(t, err, "purge the sessions: "+step)
			require.ErrorContains(t, err, "refused")
			for _, table := range []string{"sessions", "items", "session_paths"} {
				assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM "+table), table)
			}
			assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM events WHERE session_id = ?", s.GetId()))
		})
	}
}

func TestTheModulePurgesInTheBackground(t *testing.T) {
	db, repo, owner := setUp(t)
	s := sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, s))
	require.NoError(t, itemsqlite.New(db, zerolog.Nop()).Upsert(t.Context(), owner, itemtest.Text(s.GetId(), "x")))
	_, err := repo.Delete(t.Context(), owner, s.GetId())
	require.NoError(t, err)

	app := fxtest.New(t, fx.Supply(db, zerolog.Nop()), sqlite.Module)
	app.RequireStart()
	defer app.RequireStop()

	assert.Eventually(t, func() bool {
		return count(t, db, "SELECT count(*) FROM sessions") == 0
	}, 5*time.Second, 10*time.Millisecond)
}

func TestThePurgeRemovesTheCardsAndAssetsOfADeletedSession(t *testing.T) {
	db, repo, owner := setUp(t)
	cards := cardsqlite.New(db)
	gone, kept := sessiontest.Full(), sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, gone))
	require.NoError(t, repo.Create(t.Context(), owner, kept))
	for _, s := range []string{gone.GetId(), kept.GetId()} {
		require.NoError(t, cards.Put(t.Context(), owner, card.Record{SessionID: s, CardID: "crd_1", ItemID: "itm_1", State: hubloov1.CardState_CARD_STATE_SHOWN}))
		require.NoError(t, cards.PutAsset(t.Context(), owner, s, card.Asset{ID: "ast_1", SHA256: "aa", Size: 3}, []byte("png")))
	}
	require.NoError(t, cards.PutAsset(t.Context(), owner, gone.GetId(), card.Asset{ID: "ast_2", SHA256: "bb", Size: 3}, []byte("pdf")))
	_, err := repo.Delete(t.Context(), owner, gone.GetId())
	require.NoError(t, err)

	_, err = sqlite.Purge(t.Context(), db, zerolog.Nop())

	require.NoError(t, err)
	assert.Zero(t, count(t, db, "SELECT count(*) FROM cards WHERE session_id = ?", gone.GetId()))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM card_assets WHERE session_id = ?", gone.GetId()))
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM cards WHERE session_id = ?", kept.GetId()))
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM card_assets WHERE session_id = ?", kept.GetId()))
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM card_blobs"), "the blob nothing refers to goes")
	assert.Zero(t, count(t, db, "SELECT count(*) FROM sessions WHERE id = ?", gone.GetId()))
}

func TestThePurgeKeepsABlobAForkStillUses(t *testing.T) {
	db, repo, owner := setUp(t)
	cards := cardsqlite.New(db)
	origin, fork := sessiontest.Full(), sessiontest.Full()
	require.NoError(t, repo.Create(t.Context(), owner, origin))
	require.NoError(t, repo.Create(t.Context(), owner, fork))
	require.NoError(t, cards.Put(t.Context(), owner, card.Record{SessionID: origin.GetId(), CardID: "crd_1", ItemID: "itm_1", State: hubloov1.CardState_CARD_STATE_SHOWN}))
	require.NoError(t, cards.PutAsset(t.Context(), owner, origin.GetId(), card.Asset{ID: "ast_1", SHA256: "aa", Size: 3}, []byte("png")))
	require.NoError(t, cards.Copy(t.Context(), owner, origin.GetId(), fork.GetId(), map[string]string{"itm_1": "itm_2"}))
	_, err := repo.Delete(t.Context(), owner, origin.GetId())
	require.NoError(t, err)

	_, err = sqlite.Purge(t.Context(), db, zerolog.Nop())

	require.NoError(t, err)
	_, data, err := cards.Asset(t.Context(), owner, fork.GetId(), "ast_1")
	require.NoError(t, err)
	assert.Equal(t, []byte("png"), data)
	assert.Equal(t, 1, count(t, db, "SELECT count(*) FROM card_blobs"))
	assert.Zero(t, count(t, db, "SELECT count(*) FROM cards WHERE session_id = ?", origin.GetId()))
}
