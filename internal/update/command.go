package update

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"io"
	"path/filepath"

	"github.com/spf13/cobra"

	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/pkg/kit/system"
	"github.com/hubloo/hubloo/pkg/version"
)

// Implementations make the pieces of an update.
type Implementations struct {
	// ServiceManager makes the manager of the job of the installed service.
	ServiceManager install.NewServiceManager
	// Downloader makes the Downloader of the feed and the archives.
	Downloader func() Downloader
	// Feed makes the Feed at url, read with downloader and checked with signatures.
	Feed func(url string, downloader Downloader, signatures SignatureVerifier) Feed
	// Signatures makes the SignatureVerifier of the public key, base64.
	Signatures func(publicKey string) (SignatureVerifier, error)
	// Code makes the CodeVerifier that requires a Developer ID of team.
	Code func(team string, sys system.System) (CodeVerifier, error)
}

// Settings are the settings of the updates of a build.
type Settings struct {
	FeedURL   string
	PublicKey string
	TeamID    string
}

// Options are what a run of hubloo update is asked.
type Options struct {
	// Current is the version of the running hubloo, which the feed is compared with.
	Current string
	// Self is the path of the running hubloo, its links resolved.
	Self string
	// Check only says whether a newer release is available.
	Check bool
}

// Command is `hubloo update`: it updates the service hubloo install installed to the newest
// release of the feed, or with --check only says whether there is one.
func Command(impl Implementations) *cobra.Command {
	var (
		check bool
		feed  string
	)
	cmd := &cobra.Command{
		Use:   "update",
		Short: "Update the service hubloo install installed to the newest release",
		Long: "Update reads the feed of the archives of the service, takes the newest release greater than the " +
			"version of this hubloo, checks its EdDSA signature and the code signatures of its binaries, replaces " +
			"the binaries hubloo install installed and restarts the service, whose sessions resume. It compares " +
			"the feed with its own version, so it runs as the installed hubloo, " + install.Dir("~") + "/hubloo. " +
			"A service that does not run is started again, up to date or not.",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			sys := system.New()
			self, err := sys.Executable()
			if err == nil {
				self, err = sys.EvalSymlinks(self)
			}
			if err != nil {
				return fmt.Errorf("find the running binary: %w", err)
			}
			settings := Settings{FeedURL: cmp.Or(feed, FeedURL), PublicKey: PublicKey, TeamID: TeamID}
			options := Options{Current: version.Version, Self: self, Check: check}
			return Run(cmd.Context(), impl, settings, options, cmd.OutOrStdout())
		},
	}
	cmd.Flags().BoolVar(&check, "check", false, "only say whether a newer release is available")
	cmd.Flags().StringVar(&feed, "feed", "", "read this feed instead of the one of the build")
	return cmd
}

// Run updates the installed service from the running version to the newest release the feed of
// settings offers, or with Check only says whether there is one. An installed service that does
// not run is started again.
func Run(ctx context.Context, impl Implementations, settings Settings, options Options, w io.Writer) error {
	if settings.FeedURL == "" || settings.PublicKey == "" {
		return fmt.Errorf("this build has no feed of updates, or no key to check them with: a release built "+
			"with the settings of docs/release.md has both: %w", ErrNoFeed)
	}
	sys := system.New()
	home, err := sys.HomeDir()
	if err != nil {
		return fmt.Errorf("find the home directory: %w", err)
	}
	installer, err := install.New(impl.ServiceManager)
	if err != nil {
		return err //nolint:wrapcheck // the installer says what failed
	}
	dir := install.Dir(home)
	state, err := installer.State(ctx)
	installed := err == nil
	switch {
	case installed && !options.Check && !sameFile(options.Self, filepath.Join(dir, install.ServiceName)):
		return fmt.Errorf("hubloo update compares the feed with its own version: run the installed hubloo, %s, "+
			"not %s: %w", filepath.Join(dir, install.ServiceName), options.Self, ErrNotInstalledBinary)
	case err != nil && !errors.Is(err, install.ErrNotInstalled) && !errors.Is(err, install.ErrAppService):
		return err //nolint:wrapcheck // the installer says what failed
	}
	signatures, err := impl.Signatures(settings.PublicKey)
	if err != nil {
		return err
	}
	downloader := impl.Downloader()
	release, ok, err := Newest(ctx, impl.Feed(settings.FeedURL, downloader, signatures), options.Current)
	if err != nil {
		return err
	}
	switch {
	case !ok:
		if err := say(w, "hubloo %s is up to date", options.Current); err != nil || !installed || state.Running {
			return err
		}
		if options.Check {
			return say(w, "its service does not run: hubloo update starts it")
		}
		if err := say(w, "its service does not run: starting it"); err != nil {
			return err
		}
		return installer.Restart(ctx, w) //nolint:wrapcheck // the installer says what failed
	case options.Check:
		return say(w, "hubloo %s is available, this is %s: run hubloo update", release.Version, options.Current)
	}
	if settings.TeamID == "" {
		return fmt.Errorf("this build knows no team to check the code of an update against: %w", ErrNoFeed)
	}
	code, err := impl.Code(settings.TeamID, sys)
	if err != nil {
		return err
	}
	return NewUpdater(dir, downloader, signatures, code, installer).Install(ctx, release, w)
}
