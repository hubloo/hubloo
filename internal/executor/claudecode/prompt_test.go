package claudecode_test

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor/claudecode"
)

func TestSystemPromptAsksToNameAndCompleteTheSession(t *testing.T) {
	prompt := claudecode.SystemPrompt()

	assert.Contains(t, prompt, "`set_title`")
	assert.Contains(t, prompt, "`complete_session`")
	assert.Contains(t, prompt, "only when nothing is left to do")
	assert.Contains(t, prompt, "`"+claudecode.AgentToolsServer+"`")
}

func TestTheSystemPromptTellsTheCards(t *testing.T) {
	prompt := claudecode.SystemPrompt()

	assert.Equal(t, 3, claudecode.SystemPromptVersion)
	assert.Contains(t, prompt, `"+hubloo card"`)
	for _, prefix := range []string{"show_", "request_", "ask_"} {
		assert.NotContains(t, prompt, prefix, "the prompt names no tool of the cards")
	}
}

// TestTheSystemPromptLeavesApprovalsToThePermissionMode keeps the agent from asking with a card
// whether it may act: a session the user runs without permission prompts would still stop on it.
func TestTheSystemPromptLeavesApprovalsToThePermissionMode(t *testing.T) {
	prompt := strings.Join(strings.Fields(claudecode.SystemPrompt()), " ")

	assert.NotContains(t, prompt, "approv")
	assert.Contains(t, prompt, "Never ask with a card whether you may take an action: the permission mode of the session settles that.")
}

// TestTheSystemPromptSearchesTheCardsAsTheHiddenSearch pins the search the prompt asks for to the
// one of testdata/toolsearch.jsonl that the translator hides: a search past the 5 results
// ToolSearch gives by default, so that the agent finds every tool of the cards.
func TestTheSystemPromptSearchesTheCardsAsTheHiddenSearch(t *testing.T) {
	data, err := os.ReadFile(filepath.Join("testdata", "toolsearch.jsonl"))
	require.NoError(t, err)
	var search struct {
		Query      string `json:"query"`
		MaxResults int    `json:"max_results"`
	}
	for line := range strings.Lines(string(data)) {
		if !strings.Contains(line, `"id":"toolu_01Cards"`) {
			continue
		}
		var entry struct {
			Message struct {
				Content []struct {
					Input json.RawMessage `json:"input"`
				} `json:"content"`
			} `json:"message"`
		}
		require.NoError(t, json.Unmarshal([]byte(line), &entry))
		require.NotEmpty(t, entry.Message.Content)
		require.NoError(t, json.Unmarshal(entry.Message.Content[0].Input, &search))
	}

	assert.Contains(t, claudecode.SystemPrompt(),
		fmt.Sprintf("query %q and `max_results` %d", search.Query, search.MaxResults))
	assert.GreaterOrEqual(t, search.MaxResults, 30, "room for the 18 cards and the tools to come")
}
