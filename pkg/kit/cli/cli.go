// Package cli builds the command line of a binary: a root command named after the program, its
// subcommands, and a version command every binary answers.
package cli

import (
	"context"
	"fmt"
	"io"

	"github.com/spf13/cobra"

	"github.com/hubloo/hubloo/pkg/version"
)

// Program describes a binary: its name, its one-line summary and its subcommands.
type Program struct {
	Name     string
	Short    string
	Commands []*cobra.Command
}

// Command returns the root command of the program, with the version command and its subcommands.
func (p Program) Command() *cobra.Command {
	root := &cobra.Command{
		Use:           p.Name,
		Short:         p.Short,
		SilenceUsage:  true,
		SilenceErrors: true,
		Version:       version.Version,
	}
	root.SetVersionTemplate(versionLine(p.Name))
	root.AddCommand(&cobra.Command{
		Use:   "version",
		Short: "Print the version of " + p.Name,
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			_, err := io.WriteString(cmd.OutOrStdout(), versionLine(p.Name))
			return err //nolint:wrapcheck // the writer's error, as it is
		},
	})
	root.AddCommand(p.Commands...)
	return root
}

// Execute runs the program with args and returns the exit code: 0, or 1 after writing the error
// to stderr.
func (p Program) Execute(ctx context.Context, args []string, stdout, stderr io.Writer) int {
	root := p.Command()
	root.SetArgs(args)
	root.SetOut(stdout)
	root.SetErr(stderr)
	if err := root.ExecuteContext(ctx); err != nil {
		_, _ = fmt.Fprintf(stderr, "%s: %v\n", p.Name, err)
		return 1
	}
	return 0
}

func versionLine(name string) string {
	return fmt.Sprintf("%s %s (%s)\n", name, version.Version, version.Commit)
}
