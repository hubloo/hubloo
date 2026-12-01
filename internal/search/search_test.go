package search_test

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/search"
)

func TestWordsSplitsOnSpacesAndKeepsWhatHasALetterOrADigit(t *testing.T) {
	for _, tc := range []struct {
		query  string
		words  []string
		prefix bool
	}{
		{query: "", words: nil, prefix: false},
		{query: "   ", words: nil, prefix: false},
		{query: "fix the lo", words: []string{"fix", "the", "lo"}, prefix: true},
		{query: "fix the login ", words: []string{"fix", "the", "login"}, prefix: false},
		{query: "fix the l", words: []string{"fix", "the", "l"}, prefix: false},
		{query: `"quoted" -minus NEAR(a`, words: []string{`"quoted"`, "-minus", "NEAR(a"}, prefix: false},
		{query: `NEAR(ab)"`, words: []string{`NEAR(ab)"`}, prefix: true},
		{query: "a-b", words: []string{"a-b"}, prefix: false},
		{query: "-- ** 🚀 éa", words: []string{"éa"}, prefix: true},
		{query: "-- ** 🚀 é", words: []string{"é"}, prefix: false},
		{query: "a -- ", words: []string{"a"}, prefix: false},
		{query: "a\x00bc", words: []string{"a", "bc"}, prefix: true},
		{query: "abc\x00", words: []string{"abc"}, prefix: false},
		{query: "ab\xffc", words: []string{"abc"}, prefix: true},
		{query: "2026", words: []string{"2026"}, prefix: true},
	} {
		words, prefix := search.Words(tc.query)

		assert.Equal(t, tc.words, words, "query %q", tc.query)
		assert.Equal(t, tc.prefix, prefix, "query %q", tc.query)
	}
}

func TestLimitDefaultsAndCaps(t *testing.T) {
	assert.Equal(t, search.DefaultLimit, search.Limit(0))
	assert.Equal(t, search.DefaultLimit, search.Limit(-3))
	assert.Equal(t, 7, search.Limit(7))
	assert.Equal(t, search.MaxLimit, search.Limit(search.MaxLimit+1))
}

func TestCheckLengthCountsCharacters(t *testing.T) {
	require.NoError(t, search.CheckLength(strings.Repeat("é", search.MaxQueryLength)))
	require.ErrorIs(t, search.CheckLength(strings.Repeat("é", search.MaxQueryLength+1)), search.ErrQueryTooLong)
}

func TestTitlesOnlyHoldsForTheQueriesOfSingleCharacters(t *testing.T) {
	for query, want := range map[string]bool{
		"t": true, "a b": true, "a-b": true, "é": true, "": true,
		"te": false, "a bc": false, "x-12": false, "2026": false,
	} {
		words, _ := search.Words(query)

		assert.Equal(t, want, search.TitlesOnly(words), "query %q", query)
	}
}
