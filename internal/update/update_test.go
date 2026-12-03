package update_test

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/install"
	installmocks "github.com/hubloo/hubloo/internal/install/mocks"
	"github.com/hubloo/hubloo/internal/update"
	"github.com/hubloo/hubloo/internal/update/eddsa"
)

// releases is a feed offering its releases.
type releases []update.Release

func (r releases) Releases(context.Context) ([]update.Release, error) { return r, nil }

type brokenFeed struct{}

func (brokenFeed) Releases(context.Context) ([]update.Release, error) { return nil, update.ErrBadFeed }

func TestNewestTakesTheGreatestReleaseAboveTheRunningOne(t *testing.T) {
	feed := releases{
		{Version: "1.2.0"},
		{Version: "1.10.0"},
		{Version: "1.9.9"},
		{Version: "v2.0.0"},
		{Version: "2.0"},
		{Version: "01.0.0"},
		{Version: "1.-1.0"},
	}
	for current, want := range map[string]string{
		"1.0.0":  "1.10.0",
		"1.9.10": "1.10.0",
		"dev":    "1.10.0",
		"abc123": "1.10.0",
	} {
		release, ok, err := update.Newest(t.Context(), feed, current)

		require.NoError(t, err)
		assert.True(t, ok, current)
		assert.Equal(t, want, release.Version, current)
	}
	for _, current := range []string{"1.10.0", "1.10.1", "2.0.0"} {
		_, ok, err := update.Newest(t.Context(), feed, current)

		require.NoError(t, err)
		assert.False(t, ok, current)
	}
}

func TestNewestFailsWithItsFeed(t *testing.T) {
	_, _, err := update.Newest(t.Context(), brokenFeed{}, "1.0.0")

	require.ErrorIs(t, err, update.ErrBadFeed)
}

// keys signs as the private Sparkle key would.
type keys struct {
	public  string
	private ed25519.PrivateKey
}

func newKeys(t *testing.T) keys {
	t.Helper()
	public, private, err := ed25519.GenerateKey(rand.Reader)
	require.NoError(t, err)
	return keys{public: base64.StdEncoding.EncodeToString(public), private: private}
}

func (k keys) sign(message []byte) string {
	return base64.StdEncoding.EncodeToString(ed25519.Sign(k.private, message))
}

func (k keys) verifier(t *testing.T) update.SignatureVerifier {
	t.Helper()
	v, err := eddsa.New(k.public)
	require.NoError(t, err)
	return v
}

// archive zips files, name then content, in that order.
func archive(t *testing.T, files ...string) []byte {
	t.Helper()
	var b bytes.Buffer
	w := zip.NewWriter(&b)
	for i := 0; i < len(files); i += 2 {
		header := &zip.FileHeader{Name: files[i], Method: zip.Deflate}
		header.SetMode(0o755)
		if files[i][len(files[i])-1] == '/' {
			header.SetMode(os.ModeDir | 0o755)
		}
		f, err := w.CreateHeader(header)
		require.NoError(t, err)
		_, err = f.Write([]byte(files[i+1]))
		require.NoError(t, err)
	}
	require.NoError(t, w.Close())
	return b.Bytes()
}

var errTooLarge = errors.New("too large")

// served is a downloader serving body at url.
type served struct {
	url  string
	body []byte
	err  error
}

func (s served) Download(_ context.Context, url string, w io.Writer, limit int64) error {
	if s.err != nil {
		return s.err
	}
	if url != s.url {
		return errors.New("404 Not Found")
	}
	if int64(len(s.body)) > limit {
		return errTooLarge
	}
	_, err := w.Write(s.body)
	return err
}

// codeOf accepts the binaries signed as wanted, and records them.
type codeOf struct {
	checked map[string]string
	refuse  string
}

func (c *codeOf) Verify(_ context.Context, path, identifier string) error {
	if filepath.Base(path) == c.refuse {
		return errors.New("not signed by the team")
	}
	content, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	c.checked[identifier] = string(content)
	return nil
}

// rig is an installed service, and a release of it.
type rig struct {
	dir       string
	keys      keys
	archive   []byte
	release   update.Release
	code      *codeOf
	installer *installmocks.Installer
	out       bytes.Buffer
}

const archiveURL = "https://updates.example.com/hubloo-service-1.5.0.zip"

func newRig(t *testing.T) *rig {
	t.Helper()
	r := &rig{dir: t.TempDir(), keys: newKeys(t), code: &codeOf{checked: map[string]string{}}}
	writeFile(t, filepath.Join(r.dir, "hubloo"), "service 1.4.0")
	writeFile(t, filepath.Join(r.dir, "hubloo-runner"), "runner 1.4.0")
	r.archive = archive(t, "hubloo-runner", "runner 1.5.0", "hubloo", "service 1.5.0")
	r.release = update.Release{
		Version: "1.5.0", URL: archiveURL, Length: int64(len(r.archive)), Signature: r.keys.sign(r.archive),
	}
	r.installer = installmocks.NewInstaller(t)
	return r
}

func (r *rig) updater(t *testing.T) update.Updater {
	t.Helper()
	return update.NewUpdater(r.dir, served{url: archiveURL, body: r.archive}, r.keys.verifier(t), r.code, r.installer)
}

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	require.NoError(t, os.WriteFile(path, []byte(content), 0o755)) //nolint:gosec // an executable
}

func read(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	require.NoError(t, err)
	return string(data)
}

func (r *rig) assertUntouched(t *testing.T) {
	t.Helper()
	assert.Equal(t, "service 1.4.0", read(t, filepath.Join(r.dir, "hubloo")))
	assert.Equal(t, "runner 1.4.0", read(t, filepath.Join(r.dir, "hubloo-runner")))
	entries, err := os.ReadDir(r.dir)
	require.NoError(t, err)
	assert.Len(t, entries, 2, "nothing of the update is left behind")
}

func TestInstallReplacesTheBinariesWithThoseOfTheReleaseAndRestarts(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{Loaded: true, Running: true}, nil)
	r.installer.EXPECT().Restart(mock.Anything, mock.Anything).RunAndReturn(func(_ context.Context, w io.Writer) error {
		_, err := io.WriteString(w, "listening on unix:/data/hubloo.sock and :7443\n")
		return err
	})

	require.NoError(t, r.updater(t).Install(t.Context(), r.release, &r.out))

	assert.Equal(t, "service 1.5.0", read(t, filepath.Join(r.dir, "hubloo")))
	assert.Equal(t, "runner 1.5.0", read(t, filepath.Join(r.dir, "hubloo-runner")))
	info, err := os.Stat(filepath.Join(r.dir, "hubloo"))
	require.NoError(t, err)
	assert.Equal(t, os.FileMode(0o755), info.Mode().Perm())
	assert.Equal(t, map[string]string{
		"com.hubloo.service": "service 1.5.0", "com.hubloo.runner": "runner 1.5.0",
	}, r.code.checked, "each binary is checked under its identifier")
	entries, err := os.ReadDir(r.dir)
	require.NoError(t, err)
	assert.Len(t, entries, 2, "nothing of the update is left behind")
	assert.Equal(t, "downloading hubloo 1.5.0 from "+archiveURL+"\n"+
		"checked the signature of the archive and the code signatures of its binaries\n"+
		"installed hubloo 1.5.0 in "+r.dir+", restarting the service\n"+
		"listening on unix:/data/hubloo.sock and :7443\n", r.out.String())
}

// unused is a downloader a test never reaches.
type unused struct{ t *testing.T }

func (u unused) Download(context.Context, string, io.Writer, int64) error {
	u.t.Error("downloaded")
	return errors.New("unused")
}

func TestInstallChecksTheServiceBeforeDownloading(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, install.ErrAppService)
	u := update.NewUpdater(r.dir, unused{t}, r.keys.verifier(t), r.code, r.installer)

	require.ErrorIs(t, u.Install(t.Context(), r.release, &r.out), install.ErrAppService)
	r.assertUntouched(t)
}

func TestInstallRefusesWithoutAnInstalledService(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, install.ErrNotInstalled)

	err := r.updater(t).Install(t.Context(), r.release, &r.out)

	require.ErrorIs(t, err, install.ErrNotInstalled)
	assert.Contains(t, err.Error(), "the service of the app updates with the app")
	r.assertUntouched(t)
}

func TestInstallRefusesAnArchiveThatIsNotTheOneSigned(t *testing.T) {
	for name, tc := range map[string]struct {
		change func(r *rig)
		want   error
	}{
		"no length":         {change: func(r *rig) { r.release.Length = 0 }, want: update.ErrBadArchive},
		"huge length":       {change: func(r *rig) { r.release.Length = 1 << 40 }, want: update.ErrBadArchive},
		"shorter":           {change: func(r *rig) { r.release.Length++ }, want: update.ErrBadArchive},
		"longer":            {change: func(r *rig) { r.release.Length-- }, want: errTooLarge},
		"another signature": {change: func(r *rig) { r.release.Signature = r.keys.sign([]byte("other")) }, want: update.ErrBadSignature},
		"another key":       {change: func(r *rig) { r.release.Signature = newKeys(t).sign(r.archive) }, want: update.ErrBadSignature},
		"not a zip": {change: func(r *rig) {
			r.archive = []byte("not a zip")
			r.release.Length, r.release.Signature = int64(len(r.archive)), r.keys.sign(r.archive)
		}, want: update.ErrBadArchive},
		"no runner": {change: func(r *rig) {
			r.archive = archive(t, "hubloo", "service 1.5.0")
			r.release.Length, r.release.Signature = int64(len(r.archive)), r.keys.sign(r.archive)
		}, want: update.ErrBadArchive},
		"something else": {change: func(r *rig) {
			r.archive = archive(t, "hubloo", "service 1.5.0", "hubloo-runner", "runner", "._hubloo", "resource fork")
			r.release.Length, r.release.Signature = int64(len(r.archive)), r.keys.sign(r.archive)
		}, want: update.ErrBadArchive},
		"a folder": {change: func(r *rig) {
			r.archive = archive(t, "hubloo", "service 1.5.0", "hubloo-runner", "runner", "extra/", "")
			r.release.Length, r.release.Signature = int64(len(r.archive)), r.keys.sign(r.archive)
		}, want: update.ErrBadArchive},
		"a path": {change: func(r *rig) {
			r.archive = archive(t, "hubloo", "service 1.5.0", "hubloo-runner", "runner", "../hubloo", "elsewhere")
			r.release.Length, r.release.Signature = int64(len(r.archive)), r.keys.sign(r.archive)
		}, want: update.ErrBadArchive},
		"twice the service": {change: func(r *rig) {
			r.archive = archive(t, "hubloo", "service 1.5.0", "hubloo", "another", "hubloo-runner", "runner")
			r.release.Length, r.release.Signature = int64(len(r.archive)), r.keys.sign(r.archive)
		}, want: update.ErrBadArchive},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)
			tc.change(r)

			err := r.updater(t).Install(t.Context(), r.release, &r.out)

			require.ErrorIs(t, err, tc.want)
			r.assertUntouched(t)
		})
	}
}

func TestInstallRefusesBinariesNotSignedByTheTeam(t *testing.T) {
	for _, binary := range []string{"hubloo", "hubloo-runner"} {
		t.Run(binary, func(t *testing.T) {
			r := newRig(t)
			r.code.refuse = binary
			r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)

			err := r.updater(t).Install(t.Context(), r.release, &r.out)

			require.ErrorContains(t, err, "the code of "+binary+": not signed by the team")
			r.assertUntouched(t)
		})
	}
}

func TestInstallFailsWhenTheDownloadFails(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)
	u := update.NewUpdater(r.dir, served{err: errors.New("offline")}, r.keys.verifier(t), r.code, r.installer)

	require.ErrorContains(t, u.Install(t.Context(), r.release, &r.out), "download the archive: offline")
	r.assertUntouched(t)
}

func TestInstallFailsWhereItCannotStage(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)
	u := update.NewUpdater(filepath.Join(r.dir, "missing"), served{url: archiveURL, body: r.archive},
		r.keys.verifier(t), r.code, r.installer)

	require.ErrorContains(t, u.Install(t.Context(), r.release, &r.out), "prepare the update")
}

// failing renames as os.Rename does, but fails the renames into the installed name.
func failing(name string) func(from, to string) error {
	return func(from, to string) error {
		if filepath.Base(to) == name {
			return errors.New("disk full")
		}
		return os.Rename(from, to)
	}
}

func (r *rig) renaming(t *testing.T, rename func(from, to string) error) update.Updater {
	t.Helper()
	return update.NewUpdaterRenaming(r.dir, served{url: archiveURL, body: r.archive}, r.keys.verifier(t), r.code,
		r.installer, rename)
}

func TestInstallLeavesTheInstalledBinariesWhenOneCannotBeReplaced(t *testing.T) {
	for _, name := range []string{"hubloo-runner", "hubloo"} {
		t.Run(name, func(t *testing.T) {
			r := newRig(t)
			r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)

			err := r.renaming(t, failing(name)).Install(t.Context(), r.release, &r.out)

			require.ErrorContains(t, err, "replace "+name+": disk full")
			assert.Contains(t, err.Error(), "the installed binaries are left as they were")
			r.assertUntouched(t)
		})
	}
}

func TestInstallPutsBackTheBinariesWhenTheServiceDoesNotRestart(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)
	restarts := 0
	r.installer.EXPECT().Restart(mock.Anything, mock.Anything).RunAndReturn(func(ctx context.Context, _ io.Writer) error {
		restarts++
		if restarts == 1 {
			assert.Equal(t, "service 1.5.0", read(t, filepath.Join(r.dir, "hubloo")), "the new service restarts")
			return install.ErrNotStarted
		}
		assert.Equal(t, "service 1.4.0", read(t, filepath.Join(r.dir, "hubloo")), "the old service restarts")
		require.NoError(t, ctx.Err())
		return nil
	})
	ctx, cancel := context.WithCancel(t.Context())
	t.Cleanup(cancel)

	err := r.updater(t).Install(ctx, r.release, &r.out)

	require.ErrorIs(t, err, install.ErrNotStarted)
	assert.Contains(t, err.Error(), "put back the binaries it replaced, whose service runs again")
	assert.Equal(t, 2, restarts)
	r.assertUntouched(t)
}

func TestInstallPutsBackTheBinariesAndRestartsWhenInterrupted(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)
	ctx, cancel := context.WithCancel(t.Context())
	t.Cleanup(cancel)
	restarts := 0
	r.installer.EXPECT().Restart(mock.Anything, mock.Anything).RunAndReturn(func(restartCtx context.Context, _ io.Writer) error {
		restarts++
		if restarts == 1 {
			// Ctrl-C while the command waits for the new service to listen.
			cancel()
			return fmt.Errorf("the service did not say it listens (%w): %w", restartCtx.Err(), install.ErrNotStarted)
		}
		assert.Equal(t, "service 1.4.0", read(t, filepath.Join(r.dir, "hubloo")), "the old service restarts")
		assert.NoError(t, restartCtx.Err(), "the restart on the binaries put back outlives the interruption")
		return nil
	})

	err := r.updater(t).Install(ctx, r.release, &r.out)

	require.ErrorIs(t, err, context.Canceled)
	assert.Contains(t, err.Error(), "put back the binaries it replaced, whose service runs again")
	assert.Equal(t, 2, restarts)
	r.assertUntouched(t)
}

func TestInstallSaysWhenTheServiceRunsNeitherBinary(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)
	r.installer.EXPECT().Restart(mock.Anything, mock.Anything).Return(install.ErrNotStarted).Twice()

	err := r.updater(t).Install(t.Context(), r.release, &r.out)

	require.ErrorIs(t, err, install.ErrNotStarted)
	assert.Contains(t, err.Error(), "whose service did not restart either")
	r.assertUntouched(t)
}

func TestInstallKeepsNothingAsideWhenItCannot(t *testing.T) {
	r := newRig(t)
	require.NoError(t, os.MkdirAll(filepath.Join(r.dir, "hubloo.previous", "inside"), 0o755))
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)

	err := r.updater(t).Install(t.Context(), r.release, &r.out)

	require.ErrorContains(t, err, "keep hubloo aside")
	assert.NoFileExists(t, filepath.Join(r.dir, "hubloo-runner.previous"))
	assert.Equal(t, "service 1.4.0", read(t, filepath.Join(r.dir, "hubloo")))
	assert.Equal(t, "runner 1.4.0", read(t, filepath.Join(r.dir, "hubloo-runner")))
}

func TestInstallKeepsAsideWhatIsThere(t *testing.T) {
	r := newRig(t)
	require.NoError(t, os.Remove(filepath.Join(r.dir, "hubloo-runner")))
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)
	r.installer.EXPECT().Restart(mock.Anything, mock.Anything).Return(install.ErrNotStarted).Once()
	r.installer.EXPECT().Restart(mock.Anything, mock.Anything).Return(nil).Once()

	require.ErrorIs(t, r.updater(t).Install(t.Context(), r.release, &r.out), install.ErrNotStarted)

	assert.Equal(t, "service 1.4.0", read(t, filepath.Join(r.dir, "hubloo")))
	assert.Equal(t, "runner 1.5.0", read(t, filepath.Join(r.dir, "hubloo-runner")), "no runner to put back")
	assert.NoFileExists(t, filepath.Join(r.dir, "hubloo.previous"))
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("closed") }

func TestInstallReportsAWriterThatFails(t *testing.T) {
	r := newRig(t)
	r.installer.EXPECT().State(mock.Anything).Return(install.State{}, nil)

	require.ErrorContains(t, r.updater(t).Install(t.Context(), r.release, failingWriter{}), "write the report")
}
