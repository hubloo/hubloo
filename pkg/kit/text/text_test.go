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

func TestHeadNeverCutsACharacterInHalf(t *testing.T) {
	t.Parallel()
	assert.Equal(t, "ab"+family, text.Head("ab"+family+"cd", 3))
	assert.Equal(t, "abc", text.Head("abc", 10))
	assert.Empty(t, text.Head("abc", 0))
	assert.Equal(t, strings.Repeat(family, 2), text.Head(strings.Repeat(family, 5), 2))
}
