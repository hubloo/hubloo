// Package text measures and cuts text by the characters a reader sees: grapheme clusters, so that
// an emoji made of several code points, such as a family, counts once and is never cut in half.
package text

import "github.com/rivo/uniseg"

// Length is the number of characters of s.
func Length(s string) int {
	return uniseg.GraphemeClusterCount(s)
}

// Fits tells whether s holds at most n characters. It reads no further than the character past n,
// so that a huge text is told too long at the cost of a short one: measure a text a user or an
// agent gives with Fits rather than Length.
func Fits(s string, n int) bool {
	return len(Head(s, n)) == len(s)
}

// Head returns the first n characters of s, all of s when it holds no more.
func Head(s string, n int) string {
	if n <= 0 {
		return ""
	}
	state, end := -1, 0
	rest := s
	for count := 0; count < n && rest != ""; count++ {
		var cluster string
		cluster, rest, _, state = uniseg.FirstGraphemeClusterInString(rest, state)
		end += len(cluster)
	}
	return s[:end]
}
