package claudecode

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
)

func TestCutKeepsTheStartAndTheEnd(t *testing.T) {
	assert.Equal(t, "short", cut("short", 10))
	assert.Equal(t, "abc\n[… 4 bytes cut …]\nhij", cut("abcdefghij", 6))
}

func TestCutNeverSplitsACharacter(t *testing.T) {
	text := strings.Repeat("é", 10)

	got := cut(text, 7)

	assert.Equal(t, "é\n[… 16 bytes cut …]\né", got)
}

func TestToolOutputReadsStringsAndBlocks(t *testing.T) {
	assert.Equal(t, "plain", toolOutput(json.RawMessage(`"plain"`)))
	assert.Equal(t, "a\n[image]\nb", toolOutput(json.RawMessage(
		`[{"type":"text","text":"a"},{"type":"image"},{"type":"document"},{"type":"text","text":"b"}]`)))
	assert.Empty(t, toolOutput(json.RawMessage(`{"not":"content"}`)))
	assert.Empty(t, toolOutput(nil))
}
