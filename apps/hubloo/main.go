// Command hubloo is the service of a machine and its command line: `hubloo serve` runs the
// service the app talks to, `hubloo doctor` checks that the machine can run sessions, and
// `hubloo events` prints the events of the service.
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/spf13/cobra"

	"github.com/hubloo/hubloo/internal/app"
	"github.com/hubloo/hubloo/internal/doctor"
	"github.com/hubloo/hubloo/internal/install/launchd"
	"github.com/hubloo/hubloo/internal/tail"
	tailwebsocket "github.com/hubloo/hubloo/internal/tail/websocket"
	"github.com/hubloo/hubloo/pkg/kit/cli"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	program := cli.Program{
		Name:  "hubloo",
		Short: "The hubloo service of this machine",
		Commands: []*cobra.Command{
			app.ServeCommand(os.Stderr), doctor.Command(launchd.New), tail.Command(tailwebsocket.New),
		},
		Components: doctor.Components,
	}
	code := program.Execute(ctx, os.Args[1:], os.Stdout, os.Stderr)
	stop()
	os.Exit(code)
}
