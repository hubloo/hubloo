package claudecode

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
	"unicode/utf8"
)

// maxOutput is the size of the output of a tool kept on its item. The start and the end are kept:
// a read matters by its start, a command by its end.
const maxOutput = 64 << 10

// maxInput is the size of the input of a tool kept on its item; a cut input is no longer valid
// JSON, which only a huge write or edit reaches.
const maxInput = 256 << 10

// toolOutput turns the content of a tool_result, a string or a list of blocks, into text.
func toolOutput(content json.RawMessage) string {
	var text string
	if json.Unmarshal(content, &text) == nil {
		return text
	}
	var blocks []contentBlock
	if json.Unmarshal(content, &blocks) != nil {
		return ""
	}
	parts := make([]string, 0, len(blocks))
	for _, block := range blocks {
		switch block.Type {
		case "text":
			parts = append(parts, block.Text)
		case "image":
			parts = append(parts, "[image]")
		}
	}
	return strings.Join(parts, "\n")
}

// cut keeps the start and the end of text within limit bytes, with a marker that says how much was
// left out between them, never splitting a character.
func cut(text string, limit int) string {
	if len(text) <= limit {
		return text
	}
	end := limit / 2
	for end > 0 && !utf8.RuneStart(text[end]) {
		end--
	}
	start := len(text) - limit/2
	for start < len(text) && !utf8.RuneStart(text[start]) {
		start++
	}
	return fmt.Sprintf("%s\n[… %d bytes cut …]\n%s", text[:end], start-end, text[start:])
}

// readTool is the tool through which the agent reads a file.
const readTool = "Read"

// unchangedReads begin the answers of a Read that skips a file already in the context because it
// has not changed since: the agent may flag them as errors, but the file was read.
var unchangedReads = []string{
	"File unchanged since last read",
	"Wasted call \u2014 file unchanged since your last Read",
	"<system-reminder>This file is already in your context",
}

// alreadyRead tells whether the output of a call is a Read that found its file unchanged.
func alreadyRead(tool, output string) bool {
	if tool != readTool {
		return false
	}
	output = strings.TrimSpace(output)
	return slices.ContainsFunc(unchangedReads, func(prefix string) bool { return strings.HasPrefix(output, prefix) })
}
