// Package sqlite searches the full-text indexes of the SQLite database of the service, which the
// triggers of the schema keep up to date with the sessions, their touched paths, the projects and
// the items.
package sqlite

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"fmt"
	"strings"
	"time"

	"go.uber.org/fx"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/search"
)

// Module provides the SearchIndex of the database.
var Module = fx.Module("search.sqlite", fx.Provide(New))

const (
	// candidates is the number of the most relevant titles, project names and items, and of the
	// sessions of the most recent paths: the full-text index finds them in its own order, which
	// keeps a word found in many rows fast, at the cost of an old hit outside them never coming
	// back.
	candidates = 200
	// recentItems is the number of the items of the user holding the words that are ranked, the
	// last stored first: bm25 reads the positions of the words in each row it ranks, which for a
	// word in most items takes seconds. Last stored is the order of the rowids, not the age of the
	// items: an import stores old items after newer ones. A hit stored before them never comes
	// back; a rarer word has fewer matches anyway. Only the items the user sees and searches count,
	// so that the items of another user, of a session deleted that the purge has yet to remove, or
	// of a sub-agent, never take their place.
	recentItems = 2000
	// titleWeight raises the matches of a title over those of a path, a project or an item, since
	// a title names a whole session: a heuristic, as is the recency boost.
	titleWeight = 2.0
	// recencyDecay is the age at which the boost of a recent hit falls to half of its full value.
	recencyDecay = 30 * 24 * time.Hour
	// snippetTokens is the number of words of a snippet.
	snippetTokens = 12
	ellipsis      = "…"
)

// query searches the titles, the touched paths, the project names and the texts, and ranks them
// together. The relevance of a title, a project name or a text is its bm25 over the best bm25 of
// its kind, from 1 down to 0, so kinds whose indexes weigh words differently compare. A path
// matches with a relevance of 1: words such as a folder name hold in thousands of paths, which a
// bm25 would rank all of, so the paths are read most recent first, each session once, until
// enough sessions are found. A session matched by its title, a path or its project is one hit, of
// its best relevance; the sessions of a project are those working in its folder or below, a range
// of the index of the folders. The relevance of a hit is multiplied by a recency boost going from
// 2 for a hit of now to 1 for a very old one, so recency reorders hits of a close relevance
// without burying an old exact match. The candidates are materialized and lead the joins, CROSS
// JOIN fixing their order, so the planner never reads every row of the user instead. The snippets
// are made for the hits returned only, in one pass over the matches: looking each hit up by its
// rowid would read the list of the rows of each word once per hit. The sessions deleted, and the
// items and paths cleared, which the purge has yet to remove from the indexes, never match. Nor do
// the items of the sub-agents: a hit leads to the conversation of the session, which shows those of
// its own agent. The agent of an item is in agent_id, but in a session the backfill of the agents
// has not finished, whose older items may leave it empty whatever their agent, item_agent reads it
// from the encoded item. A CASE, which SQLite evaluates in order where it may not an OR, keeps
// item_agent off the items of the other sessions, whose content it would read for nothing. The small
// chats of the tasks, whose task_role is :panel, are left out where the candidates are picked, so that
// they never take the place of a session that shows; task_id <> ” reads them from their index.
const query = `WITH
	pending AS MATERIALIZED (SELECT session_id FROM items_agent_pending WHERE user_id = :user),
	small_chats AS MATERIALIZED (
		SELECT rid FROM sessions WHERE task_id <> '' AND task_role = :panel AND user_id = :user),
	title_candidates AS MATERIALIZED (
		SELECT rowid AS rid, rank FROM sessions_search
		WHERE sessions_search MATCH :match AND user_id = :user AND +rowid NOT IN small_chats
		ORDER BY rank LIMIT :candidates),
	path_candidates AS MATERIALIZED (
		SELECT DISTINCT p.session_id AS session_id
		FROM (SELECT rowid AS rid FROM session_paths_search
			WHERE session_paths_search MATCH :match AND user_id = :user ORDER BY rowid DESC) m
			CROSS JOIN session_paths p ON p.rid = m.rid
			CROSS JOIN sessions s ON s.id = p.session_id
		WHERE s.deleted = 0 AND s.task_role <> :panel AND NOT EXISTS (SELECT 1 FROM cleared_paths c WHERE c.rid = p.rid)
		LIMIT :others),
	project_candidates AS MATERIALIZED (
		SELECT project_id, rank FROM projects_search
		WHERE projects_search MATCH :match AND user_id = :user ORDER BY rank LIMIT :others),
	item_candidates AS MATERIALIZED (
		SELECT rid, rank FROM (
			SELECT m.rowid AS rid, m.rank AS rank FROM items_search m
				CROSS JOIN items i ON i.rid = m.rowid
				CROSS JOIN sessions s ON s.id = i.session_id
			WHERE items_search MATCH :match AND i.user_id = :user AND s.deleted = 0 AND s.task_role <> :panel
				AND i.position >= s.items_from AND i.agent_id = ''
				AND CASE WHEN NOT EXISTS (SELECT 1 FROM pending) THEN 1
					WHEN i.session_id NOT IN pending THEN 1
					ELSE item_agent(i.content) = '' END
			ORDER BY m.rowid DESC LIMIT :recent)
		ORDER BY rank LIMIT :others),
	session_matches AS (
		SELECT s.rid AS rid, c.rank / min(c.rank) OVER () * :title_weight AS relevance
		FROM title_candidates c CROSS JOIN sessions s ON s.rid = c.rid
		WHERE s.user_id = :user AND s.deleted = 0
		UNION ALL
		SELECT s.rid, 1.0
		FROM path_candidates c CROSS JOIN sessions s ON s.id = c.session_id
		WHERE s.user_id = :user
		UNION ALL
		SELECT s.rid, c.rank / min(c.rank) OVER ()
		FROM project_candidates c CROSS JOIN projects p ON p.id = c.project_id
			CROSS JOIN sessions s ON s.user_id = p.user_id
				AND s.cwd >= p.folder AND s.cwd < p.folder || '0'
				AND (s.cwd = p.folder OR substr(s.cwd, 1, length(p.folder) + 1) = p.folder || '/')
		WHERE p.user_id = :user AND p.folder <> '' AND s.deleted = 0 AND s.task_role <> :panel),
	hits AS (
		SELECT s.id AS session_id, s.title AS title, NULL AS item_rid, NULL AS item_id,
			max(m.relevance) * (1.0 + 1.0 / (1.0 + max(:now - s.updated_at, 0) / :decay)) AS score,
			s.updated_at AS time
		FROM session_matches m CROSS JOIN sessions s ON s.rid = m.rid
		GROUP BY s.rid
		UNION ALL
		SELECT s.id, s.title, i.rid, i.id,
			c.rank / min(c.rank) OVER () * (1.0 + 1.0 / (1.0 + max(:now - i.created_at, 0) / :decay)),
			i.created_at
		FROM item_candidates c CROSS JOIN items i ON i.rid = c.rid
			CROSS JOIN sessions s ON s.id = i.session_id AND s.user_id = i.user_id
		WHERE i.user_id = :user AND s.deleted = 0 AND i.position >= s.items_from),
	best AS MATERIALIZED (SELECT * FROM hits ORDER BY score DESC, time DESC LIMIT :limit),
	snippets AS MATERIALIZED (
		SELECT rowid AS rid, snippet(items_search, 0, :open, :close, :ellipsis, :tokens) AS snippet
		FROM items_search
		WHERE items_search MATCH :match AND +rowid IN (SELECT item_rid FROM best))
SELECT b.session_id, b.title, b.item_id, n.snippet, b.score, b.time
FROM best b LEFT JOIN snippets n ON n.rid = b.item_rid
ORDER BY b.score DESC, b.time DESC`

type index struct {
	db *sql.DB
}

// New returns the SearchIndex of db.
func New(db *sql.DB) search.SearchIndex {
	return &index{db: db}
}

func (x *index) Search(ctx context.Context, userID, text string, limit int) ([]*hubloov1.SearchHit, error) {
	if err := search.CheckLength(text); err != nil {
		return nil, err
	}
	words, prefix := search.Words(text)
	match := expression(words, prefix)
	if match == "" {
		return []*hubloov1.SearchHit{}, nil
	}
	// A query of single characters looks at no path, project or item: LIMIT 0 ends their
	// candidates before they read the index.
	others := candidates
	if search.TitlesOnly(words) {
		others = 0
	}
	marks, err := newMarks()
	if err != nil {
		return nil, err
	}
	rows, err := x.db.QueryContext(ctx, query,
		sql.Named("match", match),
		sql.Named("user", userID),
		sql.Named("panel", hubloov1.TaskRole_TASK_ROLE_PANEL),
		sql.Named("candidates", candidates),
		sql.Named("others", others),
		sql.Named("recent", recentItems),
		sql.Named("title_weight", titleWeight),
		sql.Named("now", time.Now().UnixNano()),
		sql.Named("decay", float64(recencyDecay.Nanoseconds())),
		sql.Named("open", marks.open),
		sql.Named("close", marks.close),
		sql.Named("ellipsis", ellipsis),
		sql.Named("tokens", snippetTokens),
		sql.Named("limit", search.Limit(limit)))
	if err != nil {
		return nil, fmt.Errorf("search: %w", err)
	}
	defer func() { _ = rows.Close() }()
	hits := []*hubloov1.SearchHit{}
	for rows.Next() {
		hit, err := scan(rows, marks)
		if err != nil {
			return nil, err
		}
		hits = append(hits, hit)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("search: %w", err)
	}
	return hits, nil
}

func scan(rows *sql.Rows, m marks) (*hubloov1.SearchHit, error) {
	var (
		sessionID, title string
		itemID, snippet  sql.NullString
		score            float64
		at               int64
	)
	if err := rows.Scan(&sessionID, &title, &itemID, &snippet, &score, &at); err != nil {
		return nil, fmt.Errorf("read a hit: %w", err)
	}
	hit := &hubloov1.SearchHit{Score: score, Time: timestamppb.New(time.Unix(0, at))}
	if itemID.Valid {
		hit.Target = &hubloov1.SearchHit_Item{Item: &hubloov1.ItemHit{
			SessionId: sessionID, SessionTitle: title, ItemId: itemID.String, Snippet: m.spans(snippet.String),
		}}
	} else {
		hit.Target = &hubloov1.SearchHit_Session{Session: &hubloov1.SessionHit{SessionId: sessionID, Title: title}}
	}
	return hit, nil
}

// expression returns the FTS5 expression finding every word of a query, as search.Words splits
// it, empty when it has none.
// Each word becomes a quoted string, its quotes doubled, so that nothing the user types is read as
// an operator (AND, OR, NOT, NEAR, -, ^, *, :, parentheses); the last one ends with the prefix
// star when it may be the beginning of a word.
func expression(words []string, prefix bool) string {
	terms := make([]string, len(words))
	for i, word := range words {
		terms[i] = `"` + strings.ReplaceAll(word, `"`, `""`) + `"`
	}
	if prefix {
		terms[len(terms)-1] += "*"
	}
	return strings.Join(terms, " ")
}

// marks are the strings around the words found in a snippet. Each search draws its own, so that
// no text, whatever characters it holds, can pass for them.
type marks struct {
	open, close string
}

func newMarks() (marks, error) {
	nonce := make([]byte, 16)
	if _, err := rand.Read(nonce); err != nil {
		return marks{}, fmt.Errorf("draw the marks of the snippets: %w", err)
	}
	encoded := hex.EncodeToString(nonce)
	return marks{open: "\x02" + encoded + "\x02", close: "\x03" + encoded + "\x03"}, nil
}

// spans splits a snippet into the pieces between its marks, those inside being the words found.
func (m marks) spans(snippet string) []*hubloov1.SnippetSpan {
	var spans []*hubloov1.SnippetSpan
	match := false
	for snippet != "" {
		mark := m.close
		if !match {
			mark = m.open
		}
		end := strings.Index(snippet, mark)
		if end < 0 {
			end = len(snippet)
		}
		if end > 0 {
			spans = append(spans, &hubloov1.SnippetSpan{Text: snippet[:end], Match: match})
		}
		if end == len(snippet) {
			break
		}
		snippet = snippet[end+len(mark):]
		match = !match
	}
	return spans
}
