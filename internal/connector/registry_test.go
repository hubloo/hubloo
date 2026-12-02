package connector_test

import (
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/connector"
)

func TestRegistryResolvesTheConnectorOfAHost(t *testing.T) {
	github := &fake{id: "github", hosts: []string{"GitHub.com"}}
	other := &fake{id: "other", hosts: []string{"github.com", "gitlab.com"}}
	registry := connector.NewRegistry(github, other)

	got, err := registry.For(connector.RepoRef{Host: "github.com", Owner: "o", Name: "r"})
	require.NoError(t, err)
	assert.Equal(t, connector.ID("github"), got.ID())
	got, err = registry.For(connector.RepoRef{Host: "GITLAB.com", Owner: "o", Name: "r"})
	require.NoError(t, err)
	assert.Equal(t, connector.ID("other"), got.ID())
	_, err = registry.For(connector.RepoRef{Host: "bitbucket.org", Owner: "o", Name: "r"})
	require.ErrorIs(t, err, connector.ErrNoConnector)
	assert.Equal(t, []connector.Connector{github, other}, registry.Connectors())
}

func TestModuleProvidesTheRegistryOfTheGroup(t *testing.T) {
	var registry connector.Registry
	app := fxtest.New(t,
		fx.Supply(config.Config{}, zerolog.Nop()),
		fx.Provide(fx.Annotate(func() connector.Connector { return &fake{id: "github", hosts: []string{"github.com"}} },
			fx.ResultTags(connector.Group))),
		connector.Module,
		fx.Populate(&registry),
	)
	app.RequireStart()
	defer app.RequireStop()

	c, err := registry.For(connector.RepoRef{Host: "github.com", Owner: "o", Name: "r"})

	require.NoError(t, err)
	assert.Equal(t, connector.ID("github"), c.ID())
}

func TestModuleServesNoRepositoryWithTheConnectorsOff(t *testing.T) {
	var registry connector.Registry
	app := fxtest.New(t,
		fx.Supply(config.Config{NoConnectors: true}, zerolog.Nop()),
		fx.Provide(fx.Annotate(func() connector.Connector { return &fake{id: "github", hosts: []string{"github.com"}} },
			fx.ResultTags(connector.Group))),
		connector.Module,
		fx.Populate(&registry),
	)
	app.RequireStart()
	defer app.RequireStop()

	_, err := registry.For(connector.RepoRef{Host: "github.com", Owner: "o", Name: "r"})

	require.ErrorIs(t, err, connector.ErrNoConnector)
	assert.Empty(t, registry.Connectors())
}
