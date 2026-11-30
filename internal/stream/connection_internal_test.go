package stream

import (
	"strconv"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestTextLengthsForgetTheLeastRecentlyUsedFirst(t *testing.T) {
	var lengths textLengths
	for i := range knownItems {
		lengths.set(strconv.Itoa(i), int64(i))
	}

	_, used := lengths.get("0")
	lengths.set("1", 10)
	lengths.set("new", 3)
	lengths.set("newer", 4)

	require.True(t, used)
	got, ok := lengths.get("0")
	assert.True(t, ok)
	assert.Equal(t, int64(0), got)
	got, ok = lengths.get("1")
	assert.True(t, ok)
	assert.Equal(t, int64(10), got)
	_, ok = lengths.get("2")
	assert.False(t, ok)
	_, ok = lengths.get("3")
	assert.False(t, ok)
	got, ok = lengths.get("newer")
	assert.True(t, ok)
	assert.Equal(t, int64(4), got)
	assert.Len(t, lengths.entries, knownItems)
}
