package claudecode

import (
	"encoding/json"
	"strings"
	"time"
	"unicode"

	"github.com/hubloo/hubloo/internal/history"
	kittext "github.com/hubloo/hubloo/pkg/kit/text"
)

// titleLength is how many characters of the first prompt make a title.
const titleLength = 80

// record is the part of a line of a conversation file the history reads. Every line is a JSON
// object whose type names its kind; the conversation itself is made of the lines that carry a
// uuid (user, assistant, system, attachment), the others are bookkeeping of the executor.
type record struct {
	Type             string          `json:"type"`
	UUID             string          `json:"uuid"`
	ParentUUID       string          `json:"parentUuid"`
	Cwd              string          `json:"cwd"`
	Timestamp        string          `json:"timestamp"`
	IsSidechain      bool            `json:"isSidechain"`
	IsMeta           bool            `json:"isMeta"`
	IsCompactSummary bool            `json:"isCompactSummary"`
	Message          json.RawMessage `json:"message"`
	CustomTitle      string          `json:"customTitle"`
	AITitle          string          `json:"aiTitle"`
	Summary          string          `json:"summary"`
}

// message is the part of a Messages API message the first prompt is read from: its content is a
// string or a list of blocks.
type message struct {
	Content json.RawMessage `json:"content"`
}

// call is the part of a Messages API message the context is read from: the model and the usage of
// the call, without its content, which every summary of a conversation would otherwise copy.
type call struct {
	Model string `json:"model"`
	Usage struct {
		InputTokens              int64 `json:"input_tokens"`
		OutputTokens             int64 `json:"output_tokens"`
		CacheReadInputTokens     int64 `json:"cache_read_input_tokens"`
		CacheCreationInputTokens int64 `json:"cache_creation_input_tokens"`
	} `json:"usage"`
}

// context returns the context the call of an assistant line of the agent itself left filled,
// and its model: everything the call read, from the cache or not, and what it wrote, which the
// next call reads. ok is false for any other line, and for a line without usage, such as the
// synthetic messages of the executor.
func (r record) context() (tokens int64, model string, ok bool) {
	if r.Type != "assistant" || r.IsSidechain {
		return 0, "", false
	}
	var msg call
	if json.Unmarshal(r.Message, &msg) != nil {
		return 0, "", false
	}
	u := msg.Usage
	input := u.InputTokens + u.CacheReadInputTokens + u.CacheCreationInputTokens
	if input == 0 {
		return 0, "", false
	}
	return input + u.OutputTokens, msg.Model, true
}

type block struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

// roles maps the kinds of line that belong to the conversation to the role of their entry.
var roles = map[string]history.Role{
	"user":       history.RoleUser,
	"assistant":  history.RoleAssistant,
	"system":     history.RoleSystem,
	"attachment": history.RoleSystem,
}

func parseRecord(line []byte) (record, bool) {
	var rec record
	if err := json.Unmarshal(line, &rec); err != nil || rec.Type == "" {
		return record{}, false
	}
	return rec, true
}

func (r record) time() (time.Time, bool) {
	if r.Timestamp == "" {
		return time.Time{}, false
	}
	at, err := time.Parse(time.RFC3339Nano, r.Timestamp)
	return at, err == nil
}

// entry returns the entry of the conversation the line is, if it is one.
func (r record) entry(line []byte) (history.Entry, bool) {
	role, ok := roles[r.Type]
	if !ok {
		return history.Entry{}, false
	}
	at, _ := r.time()
	return history.Entry{
		Raw:        json.RawMessage(append([]byte(nil), line...)),
		Role:       role,
		UUID:       r.UUID,
		ParentUUID: r.ParentUUID,
		Timestamp:  at,
		Subagent:   r.IsSidechain,
	}, true
}

// prompt returns what the user typed in this line, empty when the line is no prompt: the context
// the executor injects (meta lines, summaries of a compaction, slash commands and their output,
// all wrapped in tags) and the results of tools are left out.
func (r record) prompt() string {
	if r.Type != "user" || r.IsMeta || r.IsCompactSummary || r.IsSidechain || len(r.Message) == 0 {
		return ""
	}
	var msg message
	if err := json.Unmarshal(r.Message, &msg); err != nil {
		return ""
	}
	text := ""
	var str string
	var blocks []block
	switch {
	case json.Unmarshal(msg.Content, &str) == nil:
		text = str
	case json.Unmarshal(msg.Content, &blocks) == nil:
		for _, b := range blocks {
			if b.Type == "text" {
				text = b.Text
				break
			}
		}
	}
	text = strings.Join(strings.Fields(text), " ")
	if strings.HasPrefix(text, "<") {
		return ""
	}
	return text
}

// cut shortens text to titleLength characters, on a word when it can.
func cut(text string) string {
	if kittext.Fits(text, titleLength) {
		return text
	}
	short := kittext.Head(text, titleLength)
	if i := strings.LastIndexFunc(short, unicode.IsSpace); i >= 0 && kittext.Length(short[:i]) > titleLength/2 {
		short = short[:i]
	}
	return strings.TrimRight(short, " .,;:") + "…"
}
