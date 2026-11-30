package text_test

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/pkg/kit/text"
)

// family is one character of seven code points.
const family = "👨‍👩‍👧‍👦"

func TestLengthCountsTheCharactersAReaderSees(t *testing.T) {
	t.Parallel()
	assert.Equal(t, 0, text.Length(""))
	assert.Equal(t, 5, text.Length("héllo"))
	assert.Equal(t, 1, text.Length(family))
	assert.Equal(t, 60, text.Length(strings.Repeat(family, 60)))
	assert.Equal(t, 1, text.Length("é"), "a letter and its combining accent")
}

func TestFitsTellsWhetherATextHoldsAtMostNCharacters(t *testing.T) {
	t.Parallel()
	assert.True(t, text.Fits("", 0))
	assert.True(t, text.Fits("abc", 3))
	assert.False(t, text.Fits("abcd", 3))
	assert.True(t, text.Fits(strings.Repeat(family, 60), 60))
	assert.False(t, text.Fits(strings.Repeat(family, 61), 60))
	assert.False(t, text.Fits(strings.Repeat("a", 16<<20), 200), "a huge text is too long")
}

func TestHeadNeverCutsACharacterInHalf(t *testing.T) {
	t.Parallel()
	assert.Equal(t, "ab"+family, text.Head("ab"+family+"cd", 3))
	assert.Equal(t, "abc", text.Head("abc", 10))
	assert.Empty(t, text.Head("abc", 0))
	assert.Equal(t, strings.Repeat(family, 2), text.Head(strings.Repeat(family, 5), 2))
}
