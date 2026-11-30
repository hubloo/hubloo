package cli_test

import (
	"bytes"
	"context"
	"errors"
	"testing"

	"github.com/spf13/cobra"
	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/pkg/kit/cli"
)

func program(run func() error) cli.Program {
	return cli.Program{
		Name:  "demo",
		Short: "A demo program",
		Commands: []*cobra.Command{{
			Use:  "run",
			RunE: func(*cobra.Command, []string) error { return run() },
		}},
	}
}

func TestVersionPrintsTheBuild(t *testing.T) {
	var out, errOut bytes.Buffer

	code := program(nil).Execute(t.Context(), []string{"version"}, &out, &errOut)

	assert.Equal(t, 0, code)
	assert.Equal(t, "demo dev (dev)\n", out.String())
}

func TestVersionFlagPrintsTheBuild(t *testing.T) {
	var out bytes.Buffer

	code := program(nil).Execute(t.Context(), []string{"--version"}, &out, &bytes.Buffer{})

	assert.Equal(t, 0, code)
	assert.Equal(t, "demo dev (dev)\n", out.String())
}

func TestVersionPrintsTheComponentsAfterTheProgram(t *testing.T) {
	p := program(nil)
	p.Components = func(context.Context) ([]cli.Component, error) {
		return []cli.Component{{Name: "engine", Version: "1.2.3"}, {Name: "tool", Version: "absent"}}, nil
	}
	var out bytes.Buffer

	code := p.Execute(t.Context(), []string{"version"}, &out, &bytes.Buffer{})

	assert.Equal(t, 0, code)
	assert.Equal(t, "demo dev (dev)\nengine 1.2.3\ntool absent\n", out.String())
}

func TestVersionFlagPrintsTheComponentsToo(t *testing.T) {
	p := program(nil)
	p.Components = func(context.Context) ([]cli.Component, error) {
		return []cli.Component{{Name: "engine", Version: "1.2.3"}}, nil
	}
	var out bytes.Buffer

	code := p.Execute(t.Context(), []string{"-v"}, &out, &bytes.Buffer{})

	assert.Equal(t, 0, code)
	assert.Equal(t, "demo dev (dev)\nengine 1.2.3\n", out.String())
}

func TestTheProgramAloneShowsItsHelp(t *testing.T) {
	var out bytes.Buffer

	code := program(nil).Execute(t.Context(), nil, &out, &bytes.Buffer{})

	assert.Equal(t, 0, code)
	assert.Contains(t, out.String(), "A demo program")
}

func TestAnUnknownCommandIsRefused(t *testing.T) {
	var errOut bytes.Buffer

	code := program(nil).Execute(t.Context(), []string{"bogus"}, &bytes.Buffer{}, &errOut)

	assert.Equal(t, 1, code)
	assert.Contains(t, errOut.String(), `unknown command "bogus"`)
}

func TestVersionPrintsTheProgramWhenTheComponentsCannotBeRead(t *testing.T) {
	p := program(nil)
	p.Components = func(context.Context) ([]cli.Component, error) { return nil, errors.New("broken") }
	var out, errOut bytes.Buffer

	code := p.Execute(t.Context(), []string{"version"}, &out, &errOut)

	assert.Equal(t, 1, code)
	assert.Equal(t, "demo dev (dev)\n", out.String())
	assert.Equal(t, "demo: read the versions of the components: broken\n", errOut.String())
}

func TestExecuteRunsASubcommand(t *testing.T) {
	ran := false

	code := program(func() error { ran = true; return nil }).
		Execute(t.Context(), []string{"run"}, &bytes.Buffer{}, &bytes.Buffer{})

	assert.Equal(t, 0, code)
	assert.True(t, ran)
}

func TestExecuteReportsAnError(t *testing.T) {
	var errOut bytes.Buffer

	code := program(func() error { return errors.New("broken") }).
		Execute(t.Context(), []string{"run"}, &bytes.Buffer{}, &errOut)

	assert.Equal(t, 1, code)
	assert.Equal(t, "demo: broken\n", errOut.String())
}
