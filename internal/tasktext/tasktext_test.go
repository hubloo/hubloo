package tasktext_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tasktext"
)

func TestEachRoleHasItsOwnText(t *testing.T) {
	seen := map[string]string{}
	for value, name := range hubloov1.TaskRole_name {
		text := tasktext.Text(hubloov1.TaskRole(value))
		if hubloov1.TaskRole(value) == hubloov1.TaskRole_TASK_ROLE_UNSPECIFIED {
			assert.Empty(t, text, "an ordinary session has no text")
			continue
		}
		assert.NotEmpty(t, text, name)
		assert.Contains(t, text, "`read_task`", name)
		assert.Empty(t, seen[text], "%s has the text of another role", name)
		seen[text] = name
	}
	assert.Empty(t, tasktext.Text(99), "a role this service does not know has no text")
}
