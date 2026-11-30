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
	// Components returns the versions of what the program runs with, which the version command
	// prints after the version of the program; nil when there is nothing more to print.
	Components func(ctx context.Context) ([]Component, error)
}

// Component is a piece the program runs with, and its version.
type Component struct {
	Name    string
	Version string
}

// Command returns the root command of the program, with the version command and its subcommands.
func (p Program) Command() *cobra.Command {
	root := &cobra.Command{
		Use:           p.Name,
		Short:         p.Short,
		SilenceUsage:  true,
		SilenceErrors: true,
		// An argument that names no subcommand is refused rather than ignored.
		Args: cobra.NoArgs,
		// The --version flag is the program's own rather than cobra's, whose fixed template could
		// not print the versions of the components.
		RunE: func(cmd *cobra.Command, _ []string) error {
			if printVersion, _ := cmd.Flags().GetBool("version"); printVersion {
				return p.printVersions(cmd.Context(), cmd.OutOrStdout())
			}
			return cmd.Help() //nolint:wrapcheck // the writer's error, as it is
		},
	}
	root.Flags().BoolP("version", "v", false, "Print the version of "+p.Name)
	root.AddCommand(&cobra.Command{
		Use:   "version",
		Short: "Print the version of " + p.Name,
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			return p.printVersions(cmd.Context(), cmd.OutOrStdout())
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

// printVersions writes the version of the program first, so that it shows even when the versions
// of its components cannot be read.
func (p Program) printVersions(ctx context.Context, w io.Writer) error {
	if _, err := io.WriteString(w, versionLine(p.Name)); err != nil {
		return fmt.Errorf("write the version: %w", err)
	}
	if p.Components == nil {
		return nil
	}
	components, err := p.Components(ctx)
	if err != nil {
		return fmt.Errorf("read the versions of the components: %w", err)
	}
	for _, component := range components {
		if _, err := fmt.Fprintf(w, "%s %s\n", component.Name, component.Version); err != nil {
			return fmt.Errorf("write the version: %w", err)
		}
	}
	return nil
}

func versionLine(name string) string {
	return fmt.Sprintf("%s %s (%s)\n", name, version.Version, version.Commit)
}
