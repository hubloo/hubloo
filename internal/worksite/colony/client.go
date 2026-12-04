package colony

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"github.com/hubloo/colony/pkg/client"
)

// rootVariable names the root of Colony in the environment of the user; ~/.colony without it.
const rootVariable = "COLONY_ROOT"

// errNoEnvironments is what the client answers for the environments, which this version of the
// public client of Colony does not serve.
var errNoEnvironments = fmt.Errorf("%w: the client of colony serves no environments yet", ErrIncompatibleAPI)

// colonyClient is the Service of the public client of Colony.
type colonyClient struct {
	client *client.Client
}

// ConnectClient is the Connect of the service and of hubloo doctor: the public client of Colony,
// on the root the COLONY_ROOT of environ names, else ~/.colony, which starts the service of Colony
// with program and environ when nothing answers.
func ConnectClient(program string, environ []string) (Service, error) {
	c, err := client.New(client.Options{Root: root(environ), Program: program, Environ: environ})
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrUnreachable, err)
	}
	return &colonyClient{client: c}, nil
}

// root returns the root of Colony environ names; empty for the default root.
func root(environ []string) string {
	found := ""
	for _, entry := range environ {
		if value, ok := strings.CutPrefix(entry, rootVariable+"="); ok {
			found = value
		}
	}
	return found
}

func (c *colonyClient) Version(ctx context.Context) (Version, error) {
	got, err := c.client.Version(ctx)
	version := Version{Version: got.GetVersion(), APIs: got.GetApiVersions()}
	switch {
	case errors.Is(err, client.ErrIncompatibleAPI):
		return version, fmt.Errorf("%w: %w", ErrIncompatibleAPI, err)
	case err != nil:
		return version, fmt.Errorf("%w: %w", ErrUnreachable, err)
	}
	return version, nil
}

func (c *colonyClient) Close() {
	c.client.Close()
}

func (c *colonyClient) AddRepository(context.Context, string) (string, error) {
	return "", errNoEnvironments
}

func (c *colonyClient) CreateEnvironment(context.Context, NewEnvironment) (Environment, error) {
	return Environment{}, errNoEnvironments
}

func (c *colonyClient) Environment(context.Context, string) (Environment, error) {
	return Environment{}, errNoEnvironments
}

func (c *colonyClient) RemoveEnvironment(context.Context, string, bool) error {
	return errNoEnvironments
}
