package claudecode_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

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

	assert.Equal(t, 2, claudecode.SystemPromptVersion)
	assert.Contains(t, prompt, `search the tools for "card"`)
	assert.NotContains(t, prompt, "show_", "the prompt names no tool of the cards")
	assert.NotContains(t, prompt, "request_", "the prompt names no tool of the cards")
}
