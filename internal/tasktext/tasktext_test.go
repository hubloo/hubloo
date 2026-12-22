package tasktext_test

import (
	"regexp"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/taskrun/runtools"
	runmocks "github.com/hubloo/hubloo/internal/taskrun/runtools/mocks"
	"github.com/hubloo/hubloo/internal/taskservice"
	"github.com/hubloo/hubloo/internal/taskservice/mocks"
	"github.com/hubloo/hubloo/internal/taskservice/tasktools"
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

// loaded is the query a text gives to load the tools of the tasks.
var loaded = regexp.MustCompile("`select:([^`]+)`")

func TestTheAgentsOfAnExecutionLoadTheToolsOfTheirRole(t *testing.T) {
	var tools agenttools.Registry
	fxtest.New(t, agenttools.Module, tasktools.Module, runtools.Module, fx.Provide(
		func() taskservice.Agents { return mocks.NewAgents(t) },
		func() runtools.Execution { return runmocks.NewExecution(t) },
	), fx.Populate(&tools)).RequireStart().RequireStop()
	for _, role := range []hubloov1.TaskRole{
		hubloov1.TaskRole_TASK_ROLE_ORCHESTRATOR, hubloov1.TaskRole_TASK_ROLE_WORKER, hubloov1.TaskRole_TASK_ROLE_REVIEWER,
	} {
		var want []string
		for _, tool := range tools.Tools(role) {
			want = append(want, "mcp__hubloo__"+tool.Name())
		}
		query := loaded.FindStringSubmatch(tasktext.Text(role))
		require.NotNil(t, query, role)
		assert.ElementsMatch(t, want, strings.Split(query[1], ","), role)
	}
}
