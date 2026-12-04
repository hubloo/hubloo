package claudecode

import (
	_ "embed"
)

// SystemPromptVersion is the version of the instructions added to the system prompt; it changes
// with their text.
const SystemPromptVersion = 1

//go:embed prompts/system-v1.md
var systemPrompt string

//go:embed prompts/continue.md
var continuePrompt string

// SystemPrompt returns the instructions every agent of Claude Code gets on top of its own.
func SystemPrompt() string {
	return systemPrompt
}
