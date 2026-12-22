// Package search finds the sessions of a user by their title, the files their agent touched and
// their project, and the items of their conversations by their text. The index follows the
// writes of the repositories on its own; this package only reads it.
package search

import (
	"context"
	"errors"
	"strings"
	"unicode"
	"unicode/utf8"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

const (
	// DefaultLimit is the number of hits when none is asked.
	DefaultLimit = 30
	// MaxLimit is the largest number of hits.
	MaxLimit = 100
	// MaxQueryLength is the longest query, in characters.
	MaxQueryLength = 256
	// MinPrefixLength is the fewest characters a word needs to match as the beginning of a word:
	// a single character begins too many words to rank them in time.
	MinPrefixLength = 2
)

// ErrQueryTooLong is returned for a query longer than MaxQueryLength.
var ErrQueryTooLong = errors.New("SEARCH_QUERY_TOO_LONG")

// SearchIndex finds what a user wrote and read. Every call is scoped to a user: the sessions and
// items of another user never match.
type SearchIndex interface {
	// Search returns, the best first, at most limit hits (DefaultLimit for 0 or less, MaxLimit at
	// most) for the words of query: the sessions whose title, one of the files their agent read or
	// changed, or the name of their project holds them all, each once, and the items of the
	// session's own agent whose text does, accents and case aside: a hit leads to the conversation
	// of its session, so the items of its sub-agents never match. A session belongs to a project
	// when it works in its folder or below. The last word also matches as the beginning of a word
	// when it has MinPrefixLength characters or more, unless query ends with a space; shorter, it
	// matches as a whole word. No character of query is an operator. The archived sessions,
	// imported ones included, and their items match like the others: the search is the one place
	// they appear. The small chats of the tasks (TASK_ROLE_PANEL), archived or not, and their items
	// never match: only the page of the task shows them. A query without a word has no hit; one longer than MaxQueryLength fails with
	// ErrQueryTooLong. A query whose words are too short to search anything else (TitlesOnly) finds
	// the titles only. Among the items holding the words, the last stored are ranked, a few
	// thousand at most, so that a word found in most of them stays fast: an item stored before them
	// never comes back. Last stored is not the most recent: an import stores old items after newer
	// ones.
	Search(ctx context.Context, userID, query string, limit int) ([]*hubloov1.SearchHit, error)
}

// Limit returns the number of hits to return for the limit asked.
func Limit(limit int) int {
	if limit <= 0 {
		return DefaultLimit
	}
	return min(limit, MaxLimit)
}

// Words splits a query into its words and tells whether the last one may be the beginning of a
// word, which it is unless the query ends with a space or its last run of letters and digits is
// shorter than MinPrefixLength. A word is a run of characters between spaces holding at least one
// letter or digit; the others have nothing to find. Invalid UTF-8 is dropped and a control
// character is a space.
func Words(query string) ([]string, bool) {
	query = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return ' '
		}
		return r
	}, strings.ToValidUTF8(query, ""))
	var words []string
	for _, field := range strings.Fields(query) {
		if strings.IndexFunc(field, isWordRune) >= 0 {
			words = append(words, field)
		}
	}
	last, _ := utf8.DecodeLastRuneInString(query)
	if len(words) == 0 || unicode.IsSpace(last) {
		return words, false
	}
	return words, lastRunLength(words[len(words)-1]) >= MinPrefixLength
}

// lastRunLength counts the letters and digits of the last run of them in a word, the part a
// prefix applies to.
func lastRunLength(word string) int {
	word = strings.TrimRightFunc(word, func(r rune) bool { return !isWordRune(r) })
	start := strings.LastIndexFunc(word, func(r rune) bool { return !isWordRune(r) })
	run := word
	if start >= 0 {
		_, size := utf8.DecodeRuneInString(word[start:])
		run = word[start+size:]
	}
	return utf8.RuneCountInString(run)
}

// TitlesOnly tells whether the words of a query find the titles only, which they do when none of
// them holds a run of MinPrefixLength letters or digits: a single character is in too many texts
// and paths to rank them in time, while the titles are a few thousand at most.
func TitlesOnly(words []string) bool {
	for _, word := range words {
		run := 0
		for _, r := range word {
			if !isWordRune(r) {
				run = 0
				continue
			}
			if run++; run >= MinPrefixLength {
				return false
			}
		}
	}
	return true
}

// CheckLength fails with ErrQueryTooLong for a query longer than MaxQueryLength.
func CheckLength(query string) error {
	if utf8.RuneCountInString(query) > MaxQueryLength {
		return ErrQueryTooLong
	}
	return nil
}

func isWordRune(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsNumber(r)
}
