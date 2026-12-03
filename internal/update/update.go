// Package update updates the service hubloo install installed, from the feed of the archives of
// the service (docs/release.md): it takes the newest release greater than the running one, checks
// the EdDSA signature of its archive and the code signatures of its binaries, replaces the
// installed binaries and restarts the service.
package update

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/hubloo/hubloo/internal/install"
)

// The settings of the updates, set at link time (-ldflags -X) by a release from the settings of
// docs/release.md. A build without them never updates itself, as an app built without the
// Sparkle keys.
var (
	// FeedURL is the feed of the archives of the service.
	FeedURL string
	// PublicKey is the public EdDSA key, base64, that signs the feed and the archives: the one
	// that signs the updates of the app.
	PublicKey string
	// TeamID is the team whose Developer ID signs the binaries of an archive.
	TeamID string
)

const (
	// maxArchiveSize bounds an archive, whatever its feed says.
	maxArchiveSize = 1 << 30
	// maxBinarySize bounds a binary unpacked from an archive.
	maxBinarySize = 1 << 30
)

var (
	// ErrNoFeed is returned by a build without the settings of the updates.
	ErrNoFeed = errors.New("NO_FEED")
	// ErrBadSignature is returned for a signature that does not match the public key.
	ErrBadSignature = errors.New("BAD_SIGNATURE")
	// ErrBadArchive is returned for an archive that is not the one its feed describes, or holds
	// anything but the binaries of the service.
	ErrBadArchive = errors.New("BAD_ARCHIVE")
	// ErrBadFeed is returned for a feed that cannot be read.
	ErrBadFeed = errors.New("BAD_FEED")
	// ErrNotInstalledBinary is returned by a hubloo that is not the installed one, whose version is
	// not the one of the service.
	ErrNotInstalledBinary = errors.New("NOT_INSTALLED_BINARY")
)

// Release is a version of the service a feed offers.
type Release struct {
	// Version is X.Y.Z.
	Version string
	// URL is where its archive is downloaded from.
	URL string
	// Length is the size of the archive, in bytes.
	Length int64
	// Signature is the EdDSA signature of the archive, base64.
	Signature string
}

// Feed reads the releases its feed offers, once its signature checked.
type Feed interface {
	// Releases returns the releases of the feed.
	Releases(ctx context.Context) ([]Release, error)
}

// Downloader fetches what a URL serves.
type Downloader interface {
	// Download writes to w what url serves, and fails past limit bytes.
	Download(ctx context.Context, url string, w io.Writer, limit int64) error
}

// SignatureVerifier checks EdDSA signatures with the public key of the build.
type SignatureVerifier interface {
	// Verify fails with ErrBadSignature unless signature, base64, signs message.
	Verify(message []byte, signature string) error
}

// CodeVerifier checks the code signature of a binary.
type CodeVerifier interface {
	// Verify fails unless the binary at path is signed, intact, with the identifier, by a
	// Developer ID of the team of the build.
	Verify(ctx context.Context, path, identifier string) error
}

// Updater installs a release in place of the installed service.
type Updater interface {
	// Install downloads release and checks it, replaces the installed binaries with its own and
	// restarts the service.
	Install(ctx context.Context, release Release, w io.Writer) error
}

// Newest returns the newest release of feed greater than current, ok false when there is none. A
// current version that is not X.Y.Z, as a development build has, is older than every release.
func Newest(ctx context.Context, feed Feed, current string) (Release, bool, error) {
	releases, err := feed.Releases(ctx)
	if err != nil {
		return Release{}, false, err //nolint:wrapcheck // the feed says what failed
	}
	floor, ok := parseVersion(current)
	if !ok {
		floor = [3]int{}
	}
	var (
		newest Release
		top    [3]int
		found  bool
	)
	for _, release := range releases {
		v, ok := parseVersion(release.Version)
		if !ok || !greater(v, floor) || (found && !greater(v, top)) {
			continue
		}
		newest, top, found = release, v, true
	}
	return newest, found, nil
}

// parseVersion reads X.Y.Z.
func parseVersion(text string) ([3]int, bool) {
	var v [3]int
	parts := strings.Split(text, ".")
	if len(parts) != len(v) {
		return v, false
	}
	for i, part := range parts {
		n, err := strconv.Atoi(part)
		if err != nil || n < 0 || part != strconv.Itoa(n) {
			return v, false
		}
		v[i] = n
	}
	return v, true
}

func greater(a, b [3]int) bool {
	for i := range a {
		if a[i] != b[i] {
			return a[i] > b[i]
		}
	}
	return false
}

// binaries are the names of the binaries of an archive, in the order they replace the installed
// ones: the runner first, since the service starts no runner but the one next to it.
var binaries = []string{install.RunnerName, install.ServiceName}

type updater struct {
	dir        string
	downloader Downloader
	signatures SignatureVerifier
	code       CodeVerifier
	installer  install.Installer
	rename     func(from, to string) error
}

// NewUpdater returns the Updater of the service installer installed in dir: it downloads with
// downloader, checks the archives with signatures and the binaries with code.
func NewUpdater(
	dir string, downloader Downloader, signatures SignatureVerifier, code CodeVerifier, installer install.Installer,
) Updater {
	return &updater{
		dir: dir, downloader: downloader, signatures: signatures, code: code, installer: installer, rename: os.Rename,
	}
}

func (u *updater) Install(ctx context.Context, release Release, w io.Writer) error {
	if _, err := u.installer.State(ctx); err != nil {
		return fmt.Errorf("hubloo update updates the service hubloo install installed, and the service of the app "+
			"updates with the app: %w", err)
	}
	if release.Length <= 0 || release.Length > maxArchiveSize {
		return fmt.Errorf("the feed gives the archive a length of %d bytes: %w", release.Length, ErrBadArchive)
	}
	if err := say(w, "downloading hubloo %s from %s", release.Version, release.URL); err != nil {
		return err
	}
	var archive bytes.Buffer
	if err := u.downloader.Download(ctx, release.URL, &archive, release.Length); err != nil {
		return fmt.Errorf("download the archive: %w", err)
	}
	if int64(archive.Len()) != release.Length {
		return fmt.Errorf("the archive holds %d bytes, its feed says %d: %w", archive.Len(), release.Length, ErrBadArchive)
	}
	if err := u.signatures.Verify(archive.Bytes(), release.Signature); err != nil {
		return fmt.Errorf("the archive is not signed with the key of this build: %w", err)
	}
	stage, err := os.MkdirTemp(u.dir, ".update-*")
	if err != nil {
		return fmt.Errorf("prepare the update: %w", err)
	}
	defer func() { _ = os.RemoveAll(stage) }()
	if err := unpack(archive.Bytes(), stage); err != nil {
		return err
	}
	for _, binary := range []struct{ name, identifier string }{
		{install.ServiceName, install.ServiceIdentifier}, {install.RunnerName, install.RunnerIdentifier},
	} {
		if err := u.code.Verify(ctx, filepath.Join(stage, binary.name), binary.identifier); err != nil {
			return fmt.Errorf("the code of %s: %w", binary.name, err)
		}
	}
	if err := say(w, "checked the signature of the archive and the code signatures of its binaries"); err != nil {
		return err
	}
	return u.swap(ctx, stage, release, w)
}

// swap puts the binaries of stage in place of the installed ones, which it keeps aside as
// .previous, and restarts the service. When a binary cannot be replaced, or the service does not
// listen again, it puts back the binaries it kept, and restarts the service again when it had
// restarted it; on success, it removes them.
func (u *updater) swap(ctx context.Context, stage string, release Release, w io.Writer) error {
	kept, err := u.keep()
	if err != nil {
		return err
	}
	restarted := false
	err = u.replace(stage)
	if err == nil {
		err = say(w, "installed hubloo %s in %s, restarting the service", release.Version, u.dir)
	}
	if err == nil {
		restarted = true
		err = u.installer.Restart(ctx, w)
	}
	if err == nil {
		u.discard(kept)
		return nil
	}
	if backErr := u.putBack(kept); backErr != nil {
		return fmt.Errorf("%w; the binaries it replaced could not be put back, they are the %s files of %s: %w",
			err, install.PreviousSuffix, u.dir, backErr)
	}
	if !restarted {
		return fmt.Errorf("%w; the installed binaries are left as they were", err)
	}
	_ = say(w, "put back the binaries it replaced, restarting the service again")
	// The service runs the new binaries, or none: it restarts on the ones put back, even past an
	// interruption, so that it never runs a runner of another version than its own.
	if restartErr := u.installer.Restart(context.WithoutCancel(ctx), w); restartErr != nil {
		return fmt.Errorf("%w; put back the binaries it replaced, whose service did not restart either: %w", err, restartErr)
	}
	return fmt.Errorf("%w; put back the binaries it replaced, whose service runs again", err)
}

// keep links each installed binary to its .previous name, and returns the names it kept: a binary
// that is not there has nothing to put back.
func (u *updater) keep() ([]string, error) {
	var kept []string
	for _, name := range binaries {
		path := filepath.Join(u.dir, name)
		previous := path + install.PreviousSuffix
		if err := os.Remove(previous); err != nil && !errors.Is(err, fs.ErrNotExist) {
			u.discard(kept)
			return nil, fmt.Errorf("keep %s aside: %w", name, err)
		}
		if err := os.Link(path, previous); errors.Is(err, fs.ErrNotExist) {
			continue
		} else if err != nil {
			u.discard(kept)
			return nil, fmt.Errorf("keep %s aside: %w", name, err)
		}
		kept = append(kept, name)
	}
	return kept, nil
}

// replace renames each binary of stage over the installed one: each is replaced whole, never
// written over, and the running service keeps its own until it restarts.
func (u *updater) replace(stage string) error {
	for _, name := range binaries {
		if err := u.rename(filepath.Join(stage, name), filepath.Join(u.dir, name)); err != nil {
			return fmt.Errorf("replace %s: %w", name, err)
		}
	}
	return nil
}

// putBack renames each binary kept over the one that replaced it. A binary never replaced is still
// the one kept, a link to it that rename would leave in place: the link is removed.
func (u *updater) putBack(kept []string) error {
	for _, name := range kept {
		path := filepath.Join(u.dir, name)
		previous := path + install.PreviousSuffix
		if sameFile(path, previous) {
			if err := os.Remove(previous); err != nil {
				return fmt.Errorf("put back %s: %w", name, err)
			}
			continue
		}
		if err := os.Rename(previous, path); err != nil {
			return fmt.Errorf("put back %s: %w", name, err)
		}
	}
	return nil
}

// discard removes the binaries kept aside.
func (u *updater) discard(kept []string) {
	for _, name := range kept {
		_ = os.Remove(filepath.Join(u.dir, name+install.PreviousSuffix))
	}
}

// unpack writes the service and the runner the zip archive holds into dir, and refuses an archive
// that lacks either or holds anything else.
func unpack(archive []byte, dir string) error {
	r, err := zip.NewReader(bytes.NewReader(archive), int64(len(archive)))
	if err != nil {
		return fmt.Errorf("open the archive: %w: %w", err, ErrBadArchive)
	}
	found := map[string]bool{}
	for _, f := range r.File {
		name := f.Name
		if (name != install.ServiceName && name != install.RunnerName) || !f.Mode().IsRegular() {
			return fmt.Errorf("the archive holds %q, which is not a binary of the service: %w", name, ErrBadArchive)
		}
		if found[name] {
			return fmt.Errorf("the archive holds %s twice: %w", name, ErrBadArchive)
		}
		found[name] = true
		// The name is one of the two above, never a path of the archive.
		if err := unpackFile(f, filepath.Join(dir, name)); err != nil { //nolint:gosec // a fixed name
			return err
		}
	}
	for _, name := range binaries {
		if !found[name] {
			return fmt.Errorf("the archive holds no %s: %w", name, ErrBadArchive)
		}
	}
	return nil
}

func unpackFile(f *zip.File, path string) error {
	if f.UncompressedSize64 > maxBinarySize {
		return fmt.Errorf("%s is too large: %w", f.Name, ErrBadArchive)
	}
	rc, err := f.Open()
	if err != nil {
		return fmt.Errorf("read %s from the archive: %w: %w", f.Name, err, ErrBadArchive)
	}
	defer func() { _ = rc.Close() }()
	// The size of the header is checked by the reader, which fails past it.
	if err := install.ReplaceFile(path, rc); err != nil {
		return fmt.Errorf("unpack %s: %w: %w", f.Name, err, ErrBadArchive)
	}
	return nil
}

// sameFile tells whether a and b are paths of one file.
func sameFile(a, b string) bool {
	ai, err := os.Stat(a)
	if err != nil {
		return false
	}
	bi, err := os.Stat(b)
	return err == nil && os.SameFile(ai, bi)
}

func say(w io.Writer, format string, args ...any) error {
	if _, err := fmt.Fprintf(w, format+"\n", args...); err != nil {
		return fmt.Errorf("write the report: %w", err)
	}
	return nil
}
