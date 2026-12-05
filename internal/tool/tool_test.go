package tool_test

import (
	"context"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/tool"
)

// fixed is a tool that always tells status.
type fixed tool.Status

func (f fixed) Status(context.Context) tool.Status { return tool.Status(f) }

// meeting is a tool that answers once every tool of its group was asked.
type meeting struct {
	name  string
	group *sync.WaitGroup
}

func (m meeting) Status(ctx context.Context) tool.Status {
	m.group.Done()
	done := make(chan struct{})
	go func() { m.group.Wait(); close(done) }()
	select {
	case <-done:
		return tool.Status{Name: m.name, Installed: true}
	case <-ctx.Done():
		return tool.Status{Name: m.name, Problem: tool.ProblemUnreachable}
	}
}

func TestStatusesAreByName(t *testing.T) {
	t.Parallel()
	tools := tool.NewTools([]tool.Tool{
		fixed{Name: "third", Installed: true}, fixed{Name: "colony", Installed: true}, fixed{Name: "other"},
	})

	statuses := tools.Statuses(t.Context())

	names := make([]string, 0, len(statuses))
	for _, status := range statuses {
		names = append(names, status.Name)
	}
	assert.Equal(t, []string{"colony", "other", "third"}, names)
}

func TestStatusesAskTheToolsTogether(t *testing.T) {
	t.Parallel()
	group := &sync.WaitGroup{}
	group.Add(2)
	tools := tool.NewTools([]tool.Tool{meeting{"a", group}, meeting{"b", group}})

	statuses := tools.Statuses(t.Context())

	require.Len(t, statuses, 2)
	assert.True(t, statuses[0].Installed, "a slow tool holds no other")
	assert.True(t, statuses[1].Installed)
}

func TestStatusesOfNoTool(t *testing.T) {
	t.Parallel()

	assert.Empty(t, tool.NewTools(nil).Statuses(t.Context()))
}

func TestUsable(t *testing.T) {
	t.Parallel()

	assert.True(t, tool.Status{Installed: true}.Usable())
	assert.False(t, tool.Status{Installed: true, Problem: tool.ProblemOutdated}.Usable())
	assert.False(t, tool.Status{}.Usable(), "a tool not installed is not used")
}

func TestModuleGivesTheToolsOfTheGroup(t *testing.T) {
	t.Parallel()
	var tools tool.Tools
	app := fxtest.New(t, tool.Module,
		fx.Provide(
			tool.AsTool(func() fixed { return fixed{Name: "colony", Installed: true} }),
			tool.AsTool(func() fixed { return fixed{Name: "other"} }),
		),
		fx.Populate(&tools),
	)
	app.RequireStart()
	defer app.RequireStop()

	assert.Len(t, tools.Statuses(t.Context()), 2)
}
