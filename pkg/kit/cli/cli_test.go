package cli_test

import (
	"bytes"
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
