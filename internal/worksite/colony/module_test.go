package colony_test

import (
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/tool"
	"github.com/hubloo/hubloo/internal/userenv"
	"github.com/hubloo/hubloo/internal/worksite"
	"github.com/hubloo/hubloo/internal/worksite/colony"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	"github.com/hubloo/hubloo/internal/workspace/workspacetest"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

func TestTheModuleGivesOneColonyAsTheProviderTheActivityAndATool(t *testing.T) {
	t.Parallel()
	var (
		activity worksite.Activity
		params   struct {
			fx.In
			Providers []worksite.Provider `group:"worksites"`
			Tools     []tool.Tool         `group:"tools"`
		}
	)
	app := fxtest.New(t, colony.Module,
		fx.Supply(
			fx.Annotate(system.New(), fx.As(new(system.System))),
			fx.Annotate(environ{"PATH=" + workspacetest.Dir(t)}, fx.As(new(userenv.Environment))),
			fx.Annotate(gitcli.New(zerolog.Nop()), fx.As(new(workspace.GitRepository))),
			config.Config{HomeDir: workspacetest.Dir(t)}, zerolog.Nop(),
		),
		fx.Populate(&activity, &params),
	)
	app.RequireStart()
	activity.Watch("env-a")

	app.RequireStop()

	assert.Len(t, params.Providers, 1)
	assert.Same(t, params.Providers[0], activity, "one colony, one detection")
	require.Len(t, params.Tools, 1)
	assert.Same(t, params.Tools[0], activity)
	assert.Equal(t, colony.Name, activity.Name())
}
