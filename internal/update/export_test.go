package update

import "github.com/hubloo/hubloo/internal/install"

// NewUpdaterRenaming returns the Updater NewUpdater returns, replacing the installed binaries with
// rename.
func NewUpdaterRenaming(
	dir string, downloader Downloader, signatures SignatureVerifier, code CodeVerifier, installer install.Installer,
	rename func(from, to string) error,
) Updater {
	u, _ := NewUpdater(dir, downloader, signatures, code, installer).(*updater)
	u.rename = rename
	return u
}
