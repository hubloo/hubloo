// Package searchtest is the contract every SearchIndex passes.
package searchtest

import (
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/search"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/user"
)

// Stores are the repositories that fill the index and the index itself, sharing one store.
type Stores struct {
	Users    user.UserRepository
	Sessions session.SessionRepository
	Items    item.ItemRepository
	Projects project.ProjectRepository
	Index    search.SearchIndex
	// Crowd adds to a session of a user, at once, more items of agent ('' for the session's own)
	// holding text than the index ranks for one search, so that the contract checks no item the
	// user cannot see or search takes their place.
	Crowd func(t *testing.T, userID, sessionID, agent, text string)
}

// fixture is a set of stores with a user.
type fixture struct {
	Stores
	t     *testing.T
	owner string
}

// Run runs the contract against the stores open returns, each set new and empty.
func Run(t *testing.T, open func(t *testing.T) Stores) {
	t.Helper()

	t.Run("finds a session by its title", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Fix the login page", false)
		f.session("Write the release notes", false)

		hits := f.search("login", 0)

		require.Len(t, hits, 1)
		assert.Equal(t, s.GetId(), hits[0].GetSession().GetSessionId())
		assert.Equal(t, "Fix the login page", hits[0].GetSession().GetTitle())
		assert.Equal(t, s.GetUpdateTime().AsTime(), hits[0].GetTime().AsTime())
		assert.Positive(t, hits[0].GetScore())
	})

	t.Run("finds an item by its text with a highlighted snippet", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Deploy", false)
		it := f.item(s.GetId(), "The rollout of the new cache failed on staging", time.Time{})

		hits := f.search("cache", 0)

		require.Len(t, hits, 1)
		got := hits[0].GetItem()
		require.NotNil(t, got)
		assert.Equal(t, s.GetId(), got.GetSessionId())
		assert.Equal(t, "Deploy", got.GetSessionTitle())
		assert.Equal(t, it.GetId(), got.GetItemId())
		assert.Equal(t, it.GetCreateTime().AsTime(), hits[0].GetTime().AsTime())
		assert.Equal(t, "The rollout of the new cache failed on staging", joined(got.GetSnippet()))
		assert.Equal(t, []string{"cache"}, matched(got.GetSnippet()))
	})

	t.Run("cuts a long text around the words found", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Long", false)
		long := strings.Repeat("filler ", 50) + "needle " + strings.Repeat("filler ", 50)
		f.item(s.GetId(), long, time.Time{})

		hits := f.search("needle", 0)

		require.Len(t, hits, 1)
		snippet := joined(hits[0].GetItem().GetSnippet())
		assert.Less(t, len(snippet), len(long))
		assert.Contains(t, snippet, "needle")
		assert.Contains(t, snippet, "…")
		assert.Equal(t, []string{"needle"}, matched(hits[0].GetItem().GetSnippet()))
	})

	t.Run("matches the last word as the beginning of a word while typing", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Le déploiement de la base", false)

		assert.Len(t, f.search("deplo", 0), 1)
		assert.Len(t, f.search("la déploi", 0), 1)
		assert.Empty(t, f.search("deplo ", 0), "a space ends the word")
		assert.Len(t, f.search("déploiement ", 0), 1)
		assert.Empty(t, f.search("eploiement", 0), "only the beginning of a word")
		assert.Equal(t, s.GetId(), f.search("base", 0)[0].GetSession().GetSessionId())
	})

	t.Run("matches a single character as a whole word", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Letters", false)
		single := f.item(s.GetId(), "press w to save", time.Time{})
		long := f.item(s.GetId(), "a wonderful day", time.Time{})

		assert.Empty(t, itemIDs(f.search("w", 0)), "alone, it finds the titles only")
		assert.Equal(t, []string{long.GetId()}, itemIDs(f.search("wo", 0)))
		assert.Equal(t, []string{single.GetId()}, itemIDs(f.search("save w", 0)))
	})

	t.Run("highlights only the words found in a text holding control characters", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Controls", false)
		body := "\x02odd\x03 bytes around the login \x03"
		f.item(s.GetId(), body, time.Time{})

		hits := f.search("login", 0)

		require.Len(t, hits, 1)
		assert.Equal(t, body, joined(hits[0].GetItem().GetSnippet()))
		assert.Equal(t, []string{"login"}, matched(hits[0].GetItem().GetSnippet()))
	})

	t.Run("finds only what holds every word", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Sessions", false)
		both := f.item(s.GetId(), "the login fails after the deploy", time.Time{})
		f.item(s.GetId(), "the login works", time.Time{})
		f.item(s.GetId(), "the deploy works", time.Time{})

		hits := f.search("deploy login", 0)

		assert.Equal(t, []string{both.GetId()}, itemIDs(hits))
	})

	t.Run("ignores accents and case", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Accents", false)
		accented := f.item(s.GetId(), "Le DÉPLOIEMENT a échoué cet été", time.Time{})
		plain := f.item(s.GetId(), "rien a signaler, ete calme", time.Time{})

		assert.Equal(t, []string{accented.GetId()}, itemIDs(f.search("deploiement", 0)))
		assert.Equal(t, []string{accented.GetId()}, itemIDs(f.search("ÉCHOUÉ", 0)))
		assert.ElementsMatch(t, []string{accented.GetId(), plain.GetId()}, itemIDs(f.search("été", 0)))
		decomposed := "été"
		assert.ElementsMatch(t, []string{accented.GetId(), plain.GetId()}, itemIDs(f.search(decomposed, 0)))
	})

	t.Run("finds words of any script", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Scripts", false)
		cyrillic := f.item(s.GetId(), "Привет, мир", time.Time{})
		greek := f.item(s.GetId(), "Καλημέρα κόσμε", time.Time{})
		emoji := f.item(s.GetId(), "ship it 🚀 now", time.Time{})

		assert.Equal(t, []string{cyrillic.GetId()}, itemIDs(f.search("прив", 0)))
		assert.Equal(t, []string{greek.GetId()}, itemIDs(f.search("καλημέρα", 0)))
		assert.Equal(t, []string{emoji.GetId()}, itemIDs(f.search("ship 🚀 now", 0)))
		assert.Empty(t, f.search("🚀", 0), "a query without a letter or a digit finds nothing")
	})

	t.Run("never reads the words of the user as operators", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Operators", false)
		near := f.item(s.GetId(), "the shop near the station", time.Time{})
		minus := f.item(s.GetId(), "fix the login", time.Time{})
		or := f.item(s.GetId(), "login or deploy", time.Time{})
		f.item(s.GetId(), "deploy now", time.Time{})

		assert.Equal(t, []string{near.GetId()}, itemIDs(f.search("NEAR", 0)), "NEAR is a word")
		assert.Empty(t, f.search("NEAR(shop station)", 0), "no NEAR group")
		assert.ElementsMatch(t, []string{minus.GetId()}, itemIDs(f.search("fix -login", 0)), "- does not exclude")
		assert.Equal(t, []string{or.GetId()}, itemIDs(f.search("login OR deploy", 0)), "OR is a word")
		assert.Empty(t, f.search("login NOT fix", 0), "NOT is a word")
		assert.Equal(t, []string{minus.GetId()}, itemIDs(f.search(`"fix" "login"`, 0)))
		assert.ElementsMatch(t, []string{minus.GetId(), or.GetId()}, itemIDs(f.search("log*", 0)))
		assert.Empty(t, f.search("text:login", 0), "no column filter")
	})

	t.Run("survives hostile input", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Hostile", false)
		f.item(s.GetId(), "a text to find", time.Time{})
		for _, query := range []string{
			`"`, `""`, `"unbalanced`, `'`, `*`, `**`, `-`, `--`, `^`, `+`, `:`, `(`, `)`, `()`, `{}`, `[]`,
			`AND`, `OR`, `NOT`, `NEAR`, `NEAR(`, `NEAR(a b, 2)`, `a AND`, `OR a`, `a NOT`, `* text`,
			`text*`, `"text`, `text"`, `te"xt`, `user_id:x`, `{text user_id}:x`, `^text`, `text^`,
			"text\x00", "\x00", "\xff\xfe", "text\xff", `'; DROP TABLE sessions; --`, `\`, `\"`, "\t\n",
			"\x02text\x03", "…",
		} {
			hits, err := f.Index.Search(t.Context(), f.owner, query, 0)
			require.NoError(t, err, "query %q", query)
			assert.NotNil(t, hits, "query %q", query)
		}
		assert.Len(t, f.search(`"text`, 0), 1)
		assert.Len(t, f.search("text\xff", 0), 1)
	})

	t.Run("finds nothing without a word", func(t *testing.T) {
		f := setUp(t, open)
		f.session("Something", false)

		for _, query := range []string{"", "   ", "-- ** ''", "!?"} {
			hits, err := f.Index.Search(t.Context(), f.owner, query, 0)
			require.NoError(t, err)
			assert.Empty(t, hits, "query %q", query)
			assert.NotNil(t, hits)
		}
	})

	t.Run("refuses a query too long", func(t *testing.T) {
		f := setUp(t, open)

		_, err := f.Index.Search(t.Context(), f.owner, strings.Repeat("é", search.MaxQueryLength+1), 0)
		require.ErrorIs(t, err, search.ErrQueryTooLong)
		_, err = f.Index.Search(t.Context(), f.owner, strings.Repeat("é", search.MaxQueryLength), 0)
		require.NoError(t, err)
	})

	t.Run("never finds what another user wrote", func(t *testing.T) {
		f := setUp(t, open)
		mine := f.session("Shared word", false)
		f.item(mine.GetId(), "shared word inside", time.Time{})
		other, err := f.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirs := &hubloov1.Session{Title: "Shared word too"}
		require.NoError(t, f.Sessions.Create(t.Context(), other.ID, theirs))
		require.NoError(t, f.Items.Upsert(t.Context(), other.ID, text(theirs.GetId(), "shared word again")))

		mineHits := f.search("shared", 0)
		theirHits, err := f.Index.Search(t.Context(), other.ID, "shared", 0)
		require.NoError(t, err)
		nobody, err := f.Index.Search(t.Context(), "usr_nobody", "shared", 0)
		require.NoError(t, err)

		assert.ElementsMatch(t, []string{mine.GetId(), mine.GetId()}, sessionIDs(mineHits))
		assert.ElementsMatch(t, []string{theirs.GetId(), theirs.GetId()}, sessionIDs(theirHits))
		assert.Empty(t, nobody)
	})

	t.Run("finds a session by a file its agent read or changed, once", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Checkout", false)
		f.session("Other work", false)
		f.call(s.GetId(), "Read", "/work/shop/internal/cart/redirect_handler.go")
		f.call(s.GetId(), "Read", "/work/shop/internal/cart/redirect_handler.go")
		f.call(s.GetId(), "NotebookEdit", "/work/shop/notes/redirect.ipynb")

		for _, query := range []string{"redirect_handler.go", "redirect", "redir", "cart/redirect", "ipynb"} {
			hits := f.search(query, 0)

			require.Len(t, hits, 1, query)
			assert.Equal(t, s.GetId(), hits[0].GetSession().GetSessionId(), query)
			assert.Equal(t, "Checkout", hits[0].GetSession().GetTitle(), query)
			assert.Positive(t, hits[0].GetScore(), query)
		}
		assert.Empty(t, f.search("redirect_handler.py", 0))
	})

	t.Run("finds a file inside the folder of its session by its path from there", func(t *testing.T) {
		f := setUp(t, open)
		s := f.sessionIn("Inside", "/home/someone/shop/")
		f.call(s.GetId(), "Read", "/home/someone/shop/billing/cart.go")
		f.call(s.GetId(), "Read", "/etc/hosts")

		assert.Empty(t, f.search("someone", 0), "the folders above the session are not its files")
		for _, query := range []string{"billing/cart.go", "cart", "etc/hosts"} {
			assert.Equal(t, []string{s.GetId()}, sessionIDs(f.search(query, 0)), query)
		}
	})

	t.Run("gives a session found by its title and its files one hit", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Fix the invoice", false)
		f.call(s.GetId(), "Read", "/work/shop/invoice.go")

		hits := f.search("invoice", 0)

		require.Len(t, hits, 1)
		assert.Equal(t, s.GetId(), hits[0].GetSession().GetSessionId())
	})

	t.Run("indexes neither the output nor the other inputs of a tool", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Tools", false)
		it := &hubloov1.Item{SessionId: s.GetId(), Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
			Name: "Grep", InputJson: `{"pattern":"needle","path":"/work/haystack"}`, Output: "/work/haystack/output.go",
		}}}
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))

		assert.Empty(t, f.search("needle", 0))
		assert.Empty(t, f.search("haystack", 0))
		assert.Empty(t, f.search("output", 0))
	})

	t.Run("finds the sessions of a project by its name", func(t *testing.T) {
		f := setUp(t, open)
		_, err := f.Projects.Ensure(t.Context(), f.owner, &hubloov1.Project{Name: "storefront", Folder: "/work/shop"})
		require.NoError(t, err)
		root := f.sessionIn("Pricing", "/work/shop")
		worktree := f.sessionIn("Taxes", "/work/shop/.worktrees/taxes")
		f.sessionIn("Neighbour", "/work/shopping")
		f.sessionIn("Copy", "/work/shop.bak")
		f.sessionIn("Old", "/work/shop-old/src")
		f.sessionIn("Elsewhere", "/work/blog")

		assert.ElementsMatch(t, []string{root.GetId(), worktree.GetId()}, sessionIDs(f.search("storefront", 0)))
		assert.ElementsMatch(t, []string{root.GetId(), worktree.GetId()}, sessionIDs(f.search("store", 0)))
	})

	t.Run("never finds the files or projects of another user", func(t *testing.T) {
		f := setUp(t, open)
		other, err := f.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirs := &hubloov1.Session{Title: "Theirs", Cwd: "/work/secret"}
		require.NoError(t, f.Sessions.Create(t.Context(), other.ID, theirs))
		read := call(theirs.GetId(), "Read", "/work/secret/private.go")
		require.NoError(t, f.Items.Upsert(t.Context(), other.ID, read))
		_, err = f.Projects.Ensure(t.Context(), other.ID, &hubloov1.Project{Name: "secret", Folder: "/work/secret"})
		require.NoError(t, err)
		f.sessionIn("Mine", "/work/secret")

		assert.Empty(t, f.search("private", 0))
		assert.Empty(t, f.search("secret", 0))
		hits, err := f.Index.Search(t.Context(), other.ID, "private", 0)
		require.NoError(t, err)
		assert.Equal(t, []string{theirs.GetId()}, sessionIDs(hits))
	})

	t.Run("forgets the files of the items cleared", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Cleared", false)
		f.call(s.GetId(), "Read", "/work/shop/forgotten.go")
		require.NoError(t, f.Items.Clear(t.Context(), f.owner, s.GetId()))

		assert.Empty(t, f.search("forgotten", 0))
	})

	t.Run("finds the titles only for a query of single characters", func(t *testing.T) {
		f := setUp(t, open)
		titled := f.session("Plan a release", false)
		other := f.session("Other", false)
		f.item(other.GetId(), "a word of an item", time.Time{})
		f.call(other.GetId(), "Read", "/work/a/b.go")

		assert.Equal(t, []string{titled.GetId()}, sessionIDs(f.search("a", 0)))
		assert.Empty(t, f.search("b", 0))
		assert.Len(t, f.search("a word", 0), 1, "a word of two characters searches the items")
	})

	t.Run("finds the items of the user behind many newer ones of another", func(t *testing.T) {
		f := setUp(t, open)
		mine := f.item(f.session("Mine", false).GetId(), "crowded word", time.Time{})
		other, err := f.Users.Create(t.Context(), "other")
		require.NoError(t, err)
		theirs := &hubloov1.Session{Kind: "claude_code", Title: "Theirs"}
		require.NoError(t, f.Sessions.Create(t.Context(), other.ID, theirs))
		f.Crowd(t, other.ID, theirs.GetId(), "", "crowded word")

		assert.Equal(t, []string{mine.GetId()}, itemIDs(f.search("crowded", 0)))
	})

	t.Run("finds the items of the user behind many of a session deleted", func(t *testing.T) {
		f := setUp(t, open)
		kept := f.item(f.session("Kept", false).GetId(), "crowded word", time.Time{})
		gone := f.session("Gone", false)
		f.Crowd(t, f.owner, gone.GetId(), "", "crowded word")
		_, err := f.Sessions.Delete(t.Context(), f.owner, gone.GetId())
		require.NoError(t, err)

		assert.Equal(t, []string{kept.GetId()}, itemIDs(f.search("crowded", 0)))
	})

	t.Run("finds the items of the session's own agent, never those of its sub-agents", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Cache audit", false)
		first := f.item(s.GetId(), "the cache holds", time.Time{})
		for range search.DefaultLimit + 10 {
			f.agentItem(s.GetId(), "tu_1", "the cache holds")
		}
		f.agentItem(s.GetId(), "tu_2", "only a sub-agent wrote this")
		last := f.item(s.GetId(), "the cache holds again", time.Time{})

		hits := f.search("cache", 0)

		assert.ElementsMatch(t, []string{first.GetId(), last.GetId()}, itemIDs(hits))
		assert.Equal(t, []string{s.GetId(), s.GetId(), s.GetId()}, sessionIDs(hits), "the title still matches")
		assert.Empty(t, f.search("sub-agent", 0))
	})

	t.Run("finds the items of the session's own agent behind many newer ones of its sub-agents", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Crowded", false)
		mine := f.item(s.GetId(), "crowded word", time.Time{})
		f.Crowd(t, f.owner, s.GetId(), "tu_1", "crowded word")

		assert.Equal(t, []string{mine.GetId()}, itemIDs(f.search("crowded", 0)))
	})

	t.Run("forgets a session deleted, its items and files", func(t *testing.T) {
		f := setUp(t, open)
		s := f.sessionIn("Forgotten title", "/work/shop")
		f.item(s.GetId(), "forgotten words", time.Time{})
		f.call(s.GetId(), "Read", "/work/shop/forgotten.go")
		_, err := f.Sessions.Delete(t.Context(), f.owner, s.GetId())
		require.NoError(t, err)

		assert.Empty(t, f.search("forgotten", 0))
		assert.Empty(t, f.search("title", 0))
	})

	t.Run("forgets the items cleared but finds the next ones", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Cleared", false)
		f.item(s.GetId(), "replaced words", time.Time{})
		require.NoError(t, f.Items.Clear(t.Context(), f.owner, s.GetId()))
		next := f.item(s.GetId(), "replacing words", time.Time{})

		hits := f.search("words", 0)
		require.Len(t, hits, 1)
		assert.Equal(t, next.GetId(), hits[0].GetItem().GetItemId())
	})

	t.Run("includes the archived sessions and their items", func(t *testing.T) {
		f := setUp(t, open)
		live := f.session("Archive test live", false)
		archived := f.session("Archive test old", true)
		f.item(live.GetId(), "archive item", time.Time{})
		f.item(archived.GetId(), "archive item", time.Time{})

		assert.ElementsMatch(t,
			[]string{live.GetId(), live.GetId(), archived.GetId(), archived.GetId()},
			sessionIDs(f.search("archive", 0)))
	})

	t.Run("leaves the small chats of the tasks out, archived or not", func(t *testing.T) {
		f := setUp(t, open)
		_, err := f.Projects.Ensure(t.Context(), f.owner, &hubloov1.Project{Name: "storefront", Folder: "/work/shop"})
		require.NoError(t, err)
		of := func(role hubloov1.TaskRole, archived bool) *hubloov1.Session {
			s := &hubloov1.Session{
				Kind: "claude_code", Title: "Share a ride", Cwd: "/work/shop", TaskId: "tsk_1", TaskRole: role, Archived: archived,
			}
			require.NoError(t, f.Sessions.Create(t.Context(), f.owner, s))
			f.item(s.GetId(), "crowded word", time.Time{})
			f.call(s.GetId(), "Edit", "/work/shop/map.go")
			return s
		}
		chat := of(hubloov1.TaskRole_TASK_ROLE_CHAT, false)
		of(hubloov1.TaskRole_TASK_ROLE_PANEL, true)
		small := of(hubloov1.TaskRole_TASK_ROLE_PANEL, false)
		f.Crowd(t, f.owner, small.GetId(), "", "crowded word")

		for by, query := range map[string]string{"title": "ride", "file": "map", "project": "storefront", "item": "crowded"} {
			assert.Equal(t, []string{chat.GetId()}, sessionIDs(f.search(query, 0)), by)
		}
	})

	t.Run("ranks the best hits first and a recent one above an old one", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Ranking", false)
		old := f.item(s.GetId(), "rollout of the cache", time.Now().AddDate(-1, 0, 0))
		recent := f.item(s.GetId(), "rollout of the cache", time.Now())
		weak := f.item(s.GetId(), "rollout "+strings.Repeat("of the long text around ", 20), time.Now())

		hits := f.search("rollout", 0)

		assert.Equal(t, []string{recent.GetId(), old.GetId(), weak.GetId()}, itemIDs(hits))
		for i := 1; i < len(hits); i++ {
			assert.GreaterOrEqual(t, hits[i-1].GetScore(), hits[i].GetScore())
		}
	})

	t.Run("returns at most the limit", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Many", false)
		for range search.MaxLimit + 1 {
			f.item(s.GetId(), "many results", time.Time{})
		}

		assert.Len(t, f.search("many", 0), search.DefaultLimit)
		assert.Len(t, f.search("many", -1), search.DefaultLimit)
		assert.Len(t, f.search("many", 5), 5)
		assert.Len(t, f.search("many", search.MaxLimit+50), search.MaxLimit)
	})

	t.Run("follows the changes of the sessions and the items", func(t *testing.T) {
		f := setUp(t, open)
		s := f.session("Before", false)
		it := f.item(s.GetId(), "first draft", time.Time{})

		s.Title = "After"
		require.NoError(t, f.Sessions.Update(t.Context(), f.owner, s))
		it.Content = &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: "second draft"}}
		require.NoError(t, f.Items.Upsert(t.Context(), f.owner, it))

		assert.Empty(t, f.search("before", 0))
		assert.Len(t, f.search("after", 0), 1)
		assert.Empty(t, f.search("first", 0))
		assert.Equal(t, []string{it.GetId()}, itemIDs(f.search("second", 0)))
		assert.Equal(t, "After", f.search("second", 0)[0].GetItem().GetSessionTitle())
	})
}

func setUp(t *testing.T, open func(t *testing.T) Stores) *fixture {
	t.Helper()
	stores := open(t)
	owner, err := stores.Users.EnsureDefault(t.Context())
	require.NoError(t, err)
	return &fixture{Stores: stores, t: t, owner: owner.ID}
}

// session creates a session of the owner with a title.
func (f *fixture) session(title string, archived bool) *hubloov1.Session {
	f.t.Helper()
	s := &hubloov1.Session{Kind: "claude_code", Title: title, Archived: archived}
	require.NoError(f.t, f.Sessions.Create(f.t.Context(), f.owner, s))
	return s
}

// item adds an item with a text to a session of the owner, created at a time unless zero.
func (f *fixture) item(sessionID, body string, created time.Time) *hubloov1.Item {
	f.t.Helper()
	it := text(sessionID, body)
	if !created.IsZero() {
		it.CreateTime = timestamppb.New(created)
	}
	require.NoError(f.t, f.Items.Upsert(f.t.Context(), f.owner, it))
	return it
}

// agentItem adds an item of a sub-agent with a text to a session of the owner.
func (f *fixture) agentItem(sessionID, agent, body string) {
	f.t.Helper()
	it := text(sessionID, body)
	it.AgentId = agent
	require.NoError(f.t, f.Items.Upsert(f.t.Context(), f.owner, it))
}

// sessionIn creates a session of the owner working in a folder.
func (f *fixture) sessionIn(title, cwd string) *hubloov1.Session {
	f.t.Helper()
	s := &hubloov1.Session{Kind: "claude_code", Title: title, Cwd: cwd}
	require.NoError(f.t, f.Sessions.Create(f.t.Context(), f.owner, s))
	return s
}

// call adds to a session of the owner a call of a tool on a file.
func (f *fixture) call(sessionID, tool, path string) {
	f.t.Helper()
	require.NoError(f.t, f.Items.Upsert(f.t.Context(), f.owner, call(sessionID, tool, path)))
}

func call(sessionID, tool, path string) *hubloov1.Item {
	key := "file_path"
	if tool == "NotebookEdit" {
		key = "notebook_path"
	}
	return &hubloov1.Item{SessionId: sessionID, Content: &hubloov1.Item_ToolCall{ToolCall: &hubloov1.ToolCall{
		Name: tool, InputJson: `{"` + key + `":"` + path + `"}`, Output: "the content of the file",
		Status: hubloov1.ToolCallStatus_TOOL_CALL_STATUS_SUCCEEDED,
	}}}
}

func (f *fixture) search(query string, limit int) []*hubloov1.SearchHit {
	f.t.Helper()
	hits, err := f.Index.Search(f.t.Context(), f.owner, query, limit)
	require.NoError(f.t, err)
	return hits
}

func text(sessionID, body string) *hubloov1.Item {
	return &hubloov1.Item{
		SessionId: sessionID,
		Content:   &hubloov1.Item_AgentText{AgentText: &hubloov1.AgentText{Text: body}},
	}
}

func joined(spans []*hubloov1.SnippetSpan) string {
	var b strings.Builder
	for _, span := range spans {
		b.WriteString(span.GetText())
	}
	return b.String()
}

func matched(spans []*hubloov1.SnippetSpan) []string {
	var words []string
	for _, span := range spans {
		if span.GetMatch() {
			words = append(words, span.GetText())
		}
	}
	return words
}

func itemIDs(hits []*hubloov1.SearchHit) []string {
	var ids []string
	for _, hit := range hits {
		if it := hit.GetItem(); it != nil {
			ids = append(ids, it.GetItemId())
		}
	}
	return ids
}

// sessionIDs returns the session of each hit, of a title or of an item.
func sessionIDs(hits []*hubloov1.SearchHit) []string {
	ids := make([]string, 0, len(hits))
	for _, hit := range hits {
		if s := hit.GetSession(); s != nil {
			ids = append(ids, s.GetSessionId())
		} else {
			ids = append(ids, hit.GetItem().GetSessionId())
		}
	}
	return ids
}
