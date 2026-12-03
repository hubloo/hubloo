package install

import (
	"github.com/spf13/cobra"
)

// Commands returns `hubloo install` and `hubloo uninstall`, whose jobs newManager defines.
func Commands(newManager NewServiceManager) []*cobra.Command {
	var (
		network Network
		mode    string
		force   bool
	)
	install := &cobra.Command{
		Use:   "install",
		Short: "Install the service of this Mac without the app, for a Mac without a screen",
		Long: "Install copies hubloo and the hubloo-runner next to it into " + Dir("~") + ", defines the job " +
			Label + " of the account, which runs them in the graphical session the Mac keeps open, " +
			"starts it and waits until it listens. Run it again to change the network.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			installer, err := New(newManager)
			if err != nil {
				return err
			}
			network.Mode = Mode(mode)
			return installer.Install(cmd.Context(), network, force, cmd.OutOrStdout())
		},
	}
	install.Flags().StringVar(&mode, "network", string(ModeOff), "open the network port: off, mtls or cloudflare")
	install.Flags().StringVar(&network.Address, "address", "",
		"where the network port listens, host:port or :port (default "+DefaultAddress+")")
	install.Flags().StringVar(&network.PublicURL, "public-url", "",
		"the https URL the apps reach the port at, written in the pairing codes")
	install.Flags().BoolVar(&force, "force", false, "install even where the app runs its own service")
	uninstall := &cobra.Command{
		Use:   "uninstall",
		Short: "Remove the service hubloo install installed, keeping its data",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			installer, err := New(newManager)
			if err != nil {
				return err
			}
			return installer.Uninstall(cmd.Context(), cmd.OutOrStdout())
		},
	}
	return []*cobra.Command{install, uninstall}
}
