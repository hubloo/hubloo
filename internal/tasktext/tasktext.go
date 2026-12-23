// Package tasktext holds the texts the agents of the chats of a task start with, one per role, on
// top of the instructions of hubloo, and the messages that start one before its user said anything.
// An ordinary session has none.
package tasktext

import (
	_ "embed"
	"fmt"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

var (
	//go:embed texts/chat.md
	chat string
	//go:embed texts/panel.md
	panel string
	//go:embed texts/orchestrator.md
	orchestrator string
	//go:embed texts/worker.md
	worker string
	//go:embed texts/reviewer.md
	reviewer string
	//go:embed texts/start_intention.md
	// startIntention names the task, then says the language to speak.
	startIntention string
)

// Text returns the text the agent of a session of role starts with, empty for an ordinary session.
func Text(role hubloov1.TaskRole) string {
	switch role {
	case hubloov1.TaskRole_TASK_ROLE_CHAT:
		return chat
	case hubloov1.TaskRole_TASK_ROLE_PANEL:
		return panel
	case hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR:
		return orchestrator
	case hubloov1.TaskRole_TASK_ROLE_WORKER:
		return worker
	case hubloov1.TaskRole_TASK_ROLE_REVIEWER:
		return reviewer
	case hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED:
	}
	return ""
}

// Name names a task for an agent: its title, and the identifier its tools take.
func Name(title, id string) string { return fmt.Sprintf("“%s” (%s)", title, id) }

// Start returns the message that starts the agent of a chat of the task name (Name) on start before its
// user said anything, empty for a start this service does not know. The user reads it at the top of the
// chat. language is the tag of the language of their app, which the agent speaks until they write in
// another; empty when it is not known.
func Start(start hubloov1.TaskStart, name, language string) string {
	if start != hubloov1.TaskStart_TASK_START_INTENTION {
		return ""
	}
	speak := "Speak, and write the task, in the language of its title and its description"
	if language != "" {
		speak = fmt.Sprintf("The app of the user is in the language %q: speak it, and write the task in it", language)
	}
	return strings.TrimSpace(fmt.Sprintf(startIntention, name, speak))
}
