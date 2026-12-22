// Package tasktext holds the texts the agents of the chats of a task start with, one per role, on
// top of the instructions of hubloo. An ordinary session has none.
package tasktext

import (
	_ "embed"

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
