// Command hubloo is the service of a machine and its command line: `hubloo serve` runs the
// service the app talks to, `hubloo doctor` checks that the machine can run sessions,
// `hubloo install`, `hubloo uninstall` and `hubloo update` install, remove and update the service
// on a Mac without the app, `hubloo pair` and `hubloo users` pair people with it and remove them,
// and `hubloo events` prints the events of the service.
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/spf13/cobra"

	"github.com/hubloo/hubloo/internal/adminctl"
	"github.com/hubloo/hubloo/internal/app"
	"github.com/hubloo/hubloo/internal/doctor"
	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/internal/install/launchd"
	"github.com/hubloo/hubloo/internal/tail"
	tailwebsocket "github.com/hubloo/hubloo/internal/tail/websocket"
	"github.com/hubloo/hubloo/internal/update"
	"github.com/hubloo/hubloo/internal/update/appcast"
	"github.com/hubloo/hubloo/internal/update/codesign"
	"github.com/hubloo/hubloo/internal/update/eddsa"
	"github.com/hubloo/hubloo/internal/update/nethttp"
	"github.com/hubloo/hubloo/pkg/kit/cli"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	program := cli.Program{
		Name:  "hubloo",
		Short: "The hubloo service of this machine",
		Commands: append([]*cobra.Command{
			app.ServeCommand(os.Stderr), doctor.Command(launchd.New), tail.Command(tailwebsocket.New),
			update.Command(update.Implementations{
				ServiceManager: launchd.New, Downloader: nethttp.New, Feed: appcast.New, Signatures: eddsa.New,
				Code: codesign.New,
			}),
			adminctl.PairCommand(adminctl.NewSocketClient), adminctl.UsersCommand(adminctl.NewSocketClient),
		}, install.Commands(launchd.New)...),
		Components: doctor.Components,
	}
	code := program.Execute(ctx, os.Args[1:], os.Stdout, os.Stderr)
	stop()
	os.Exit(code)
}
