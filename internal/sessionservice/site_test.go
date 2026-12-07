package sessionservice_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/annotation"
	imagecard "github.com/hubloo/hubloo/internal/card/image"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// siteIn creates a session working in folder and returns the site its cards read, with the id of
// the session.
func (e *env) siteIn(t *testing.T, folder string) (card.Site, string) {
	t.Helper()
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{Cwd: folder})
	require.NoError(t, err)
	e.exec.next(t)
	site, err := e.cards.Site(t.Context(), e.invocation(s.GetId(), "show_image"))
	require.NoError(t, err)
	return site, s.GetId()
}

// assetBytes returns the size of the assets a session holds.
func (e *env) assetBytes(t *testing.T, sessionID string) int64 {
	t.Helper()
	var total int64
	require.NoError(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		var err error
		total, err = tx.Cards().AssetBytes(ctx, e.owner, sessionID)
		return err
	}))
	return total
}

// write writes a file of the worksite folder, and the folders it lies in.
func write(t *testing.T, folder, path string, data []byte) {
	t.Helper()
	full := filepath.Join(folder, path)
	require.NoError(t, os.MkdirAll(filepath.Dir(full), 0o700))
	require.NoError(t, os.WriteFile(full, data, 0o600))
}

// pngOf returns a PNG image of width by height pixels.
func pngOf(t *testing.T, width, height int) []byte {
	t.Helper()
	var buf bytes.Buffer
	require.NoError(t, png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, width, height))))
	return buf.Bytes()
}

// resolved returns folder through its symbolic links, as git names it.
func resolved(t *testing.T, folder string) string {
	t.Helper()
	dir, err := filepath.EvalSymlinks(folder)
	require.NoError(t, err)
	return dir
}

func TestSiteRefusesPathsOutsideTheWorksite(t *testing.T) {
	e := newEnv(t)
	outside, folder := t.TempDir(), t.TempDir()
	write(t, outside, "secret.png", pngOf(t, 1, 1))
	write(t, folder, "inside.png", pngOf(t, 1, 1))
	require.NoError(t, os.Symlink(filepath.Join(outside, "secret.png"), filepath.Join(folder, "escape.png")))
	require.NoError(t, os.Symlink(outside, filepath.Join(folder, "elsewhere")))
	site, sessionID := e.siteIn(t, folder)

	for _, path := range []string{
		"../secret.png", "sub/../../secret.png", "/etc/hosts", filepath.Join(outside, "secret.png"), "escape.png",
		"elsewhere/secret.png", "",
	} {
		_, err := site.Read(t.Context(), path, 0)
		require.ErrorIs(t, err, card.ErrOutsideSite, path)
		_, err = site.Asset(t.Context(), path, 0)
		require.ErrorIs(t, err, card.ErrOutsideSite, path)
	}

	assert.Zero(t, e.assetBytes(t, sessionID), "nothing is copied")
	_, err := site.Asset(t.Context(), "./sub/../inside.png", 0)
	require.NoError(t, err, "a path that stays inside is taken")
}

func TestSiteReadsTheFilesOfTheWorksite(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "notes/plan.md", []byte("# Plan"))
	require.NoError(t, os.Symlink(filepath.Join("notes", "plan.md"), filepath.Join(folder, "plan.md")))
	require.NoError(t, os.Symlink(filepath.Join(folder, "notes", "plan.md"), filepath.Join(folder, "absolute.md")))
	site, _ := e.siteIn(t, folder)

	got, err := site.Read(t.Context(), "notes/plan.md", 0)
	require.NoError(t, err)
	assert.Equal(t, "# Plan", string(got))
	linked, err := site.Read(t.Context(), "plan.md", 0)
	require.NoError(t, err)
	assert.Equal(t, "# Plan", string(linked), "a link that stays inside is followed")
	_, err = site.Read(t.Context(), "absolute.md", 0)
	require.ErrorIs(t, err, card.ErrOutsideSite, "an absolute link is read as leaving, wherever it points")
	_, err = site.Read(t.Context(), "notes/plan.md", 5)
	require.ErrorIs(t, err, card.ErrAssetTooLarge)
	_, err = site.Read(t.Context(), "notes/missing.md", 0)
	require.ErrorIs(t, err, agenttools.ErrInvalidInput, "the agent can fix the path")
	_, err = site.Read(t.Context(), "notes", 0)
	require.ErrorIs(t, err, agenttools.ErrInvalidInput, "a folder is no file")
}

func TestSiteRefusesANamedPipeAtOnce(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	pipe := filepath.Join(folder, "pipe.png")
	require.NoError(t, syscall.Mkfifo(pipe, 0o600))
	site, _ := e.siteIn(t, folder)
	// A read that hangs on the pipe is released as the test ends, by a writer opening it.
	t.Cleanup(func() {
		if w, err := os.OpenFile(pipe, os.O_WRONLY|syscall.O_NONBLOCK, 0); err == nil {
			_ = w.Close()
		}
	})

	for name, call := range map[string]func() error{
		"read":  func() error { _, err := site.Read(t.Context(), "pipe.png", 0); return err },
		"asset": func() error { _, err := site.Asset(t.Context(), "pipe.png", 0); return err },
	} {
		done := make(chan error, 1)
		go func() { done <- call() }()
		select {
		case err := <-done:
			require.ErrorIs(t, err, agenttools.ErrInvalidInput, name)
		case <-time.After(waitFor):
			t.Fatalf("the %s of a named pipe hangs", name)
		}
	}
}

func TestSiteReadCapsItsLimitAtTheBase(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "big.txt", bytes.Repeat([]byte("a"), card.MaxReadBytes+1))
	site, _ := e.siteIn(t, folder)

	_, err := site.Read(t.Context(), "big.txt", card.MaxReadBytes+10)

	require.ErrorIs(t, err, card.ErrAssetTooLarge, "a limit never raises the cap of the base")
}

func TestSiteOfAFolderThatIsGoneReadsNothing(t *testing.T) {
	e := newEnv(t)
	folder := filepath.Join(t.TempDir(), "work")
	require.NoError(t, os.Mkdir(folder, 0o700))
	site, _ := e.siteIn(t, folder)
	require.NoError(t, os.Remove(folder))

	_, err := site.Read(t.Context(), "plan.md", 0)

	require.Error(t, err)
	require.NotErrorIs(t, err, card.ErrOutsideSite)
}

func TestSiteOfASessionOfAnotherUserFails(t *testing.T) {
	e := newEnv(t)
	s, _ := e.create(t)
	inv := e.invocation(s.GetId(), "show_image")
	inv.UserID = "usr_other"

	_, err := e.cards.Site(t.Context(), inv)

	require.Error(t, err)
}

func TestSiteAssetRefusesTooLargeAndUnknownMedia(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	shot := pngOf(t, 4, 4)
	write(t, folder, "shot.png", shot)
	write(t, folder, "other.png", pngOf(t, 5, 5))
	write(t, folder, "notes.txt", []byte("plain text"))
	write(t, folder, "fake.png", []byte("plain text named as an image"))
	write(t, folder, "page.html", []byte("<html><body>hi</body></html>"))
	site, sessionID := e.siteIn(t, folder)

	_, err := site.Asset(t.Context(), "shot.png", int64(len(shot)-1))
	require.ErrorIs(t, err, card.ErrAssetTooLarge, "a limit lowers the cap")
	for _, path := range []string{"notes.txt", "fake.png", "page.html"} {
		_, err = site.Asset(t.Context(), path, 0)
		require.ErrorIs(t, err, card.ErrUnsupportedMedia, path)
	}
	assert.Zero(t, e.assetBytes(t, sessionID), "nothing is copied")

	sessionservice.SetSessionAssetBytes(e.cards, int64(len(shot))+10)
	limited, err := e.cards.Site(t.Context(), e.invocation(sessionID, "show_image"))
	require.NoError(t, err)
	_, err = limited.Asset(t.Context(), "shot.png", 0)
	require.NoError(t, err)
	_, err = limited.Asset(t.Context(), "other.png", 0)
	require.ErrorIs(t, err, card.ErrAssetTooLarge, "the assets of the session would weigh too much")
	assert.Equal(t, int64(len(shot)), e.assetBytes(t, sessionID))
}

func TestSiteAssetGivesImageDimensions(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	home := pngOf(t, 3, 2)
	write(t, folder, "shots/home.png", home)
	write(t, folder, "logo.svg", []byte(`<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"></svg>`))
	write(t, folder, "spec.pdf", []byte("%PDF-1.7\n%\xe2\xe3\xcf\xd3\n"))
	site, sessionID := e.siteIn(t, folder)

	got, err := site.Asset(t.Context(), "shots/home.png", 0)

	require.NoError(t, err)
	assert.True(t, id.HasPrefix(got.GetAssetId(), "ast"))
	assert.Equal(t, "image/png", got.GetMediaType())
	assert.Equal(t, int64(len(home)), got.GetSizeBytes())
	assert.Equal(t, int32(3), got.GetWidth())
	assert.Equal(t, int32(2), got.GetHeight())
	assert.Equal(t, "home.png", got.GetName())
	var (
		stored card.Asset
		data   []byte
	)
	require.NoError(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		var err error
		stored, data, err = tx.Cards().Asset(ctx, e.owner, sessionID, got.GetAssetId())
		return err
	}))
	sum := sha256.Sum256(home)
	assert.Equal(t, card.Asset{
		ID: got.GetAssetId(), MediaType: "image/png", Name: "home.png", SHA256: hex.EncodeToString(sum[:]),
		Size: int64(len(home)), Width: 3, Height: 2,
	}, stored)
	assert.Equal(t, home, data)

	svg, err := site.Asset(t.Context(), "logo.svg", 0)
	require.NoError(t, err)
	assert.Equal(t, "image/svg+xml", svg.GetMediaType())
	assert.Zero(t, svg.GetWidth(), "only the images the service decodes have dimensions")
	pdf, err := site.Asset(t.Context(), "spec.pdf", 0)
	require.NoError(t, err)
	assert.Equal(t, "application/pdf", pdf.GetMediaType())
	assert.Zero(t, pdf.GetHeight())
}

func TestSiteAssetGivesAPhotoTheSizeItShowsWith(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "upright.jpg", kindtest.JPEG(t, 4, 2, 6))
	write(t, folder, "level.jpg", kindtest.JPEG(t, 4, 2, 1))
	site, sessionID := e.siteIn(t, folder)

	upright, err := site.Asset(t.Context(), "upright.jpg", 0)
	require.NoError(t, err)
	level, err := site.Asset(t.Context(), "level.jpg", 0)
	require.NoError(t, err)

	assert.Equal(t, [2]int32{2, 4}, [2]int32{upright.GetWidth(), upright.GetHeight()}, "its orientation turns it a quarter")
	assert.Equal(t, [2]int32{4, 2}, [2]int32{level.GetWidth(), level.GetHeight()})
	var stored card.Asset
	require.NoError(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		var err error
		stored, _, err = tx.Cards().Asset(ctx, e.owner, sessionID, upright.GetAssetId())
		return err
	}))
	assert.Equal(t, [2]int32{2, 4}, [2]int32{stored.Width, stored.Height})
}

func TestSiteAssetTakesAnSVGOnlyWhenItIsOne(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "bare.svg", []byte(`<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>`))
	write(t, folder, "page.svg", []byte(`<html><body><svg width="8" height="8"></svg></body></html>`))
	write(t, folder, "doctype.svg", []byte("<!DOCTYPE html>\n<html><svg></svg></html>"))
	write(t, folder, "prose.svg", []byte("draw it as an <svg, not a png"))
	write(t, folder, "broken.svg", []byte(`<svg xmlns="http://www.w3.org/2000/svg"><g></svg>`))
	write(t, folder, "nested.xml.svg", []byte(`<?xml version="1.0"?><doc><svg/></doc>`))
	site, _ := e.siteIn(t, folder)

	got, err := site.Asset(t.Context(), "bare.svg", 0)
	require.NoError(t, err)
	assert.Equal(t, "image/svg+xml", got.GetMediaType())
	for _, path := range []string{"page.svg", "doctype.svg", "prose.svg", "broken.svg", "nested.xml.svg"} {
		_, err := site.Asset(t.Context(), path, 0)
		require.ErrorIs(t, err, card.ErrUnsupportedMedia, path)
	}
}

func TestSiteAssetTakesTheTypesTheContentCannotTell(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "photo.heic", []byte("\x00\x00\x00\x18ftypheic\x00\x00\x00\x00mif1heic"))
	write(t, folder, "clip.mov", []byte("\x00\x00\x00\x14ftypqt  \x00\x00\x00\x00qt  "))
	write(t, folder, "clip.mp4", []byte("\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom"))
	write(t, folder, "font.woff2", []byte("wOF2\x00\x01\x00\x00"))
	site, _ := e.siteIn(t, folder)

	for path, mediaType := range map[string]string{
		"photo.heic": "image/heic", "clip.mov": "video/quicktime", "clip.mp4": "video/mp4", "font.woff2": "font/woff2",
	} {
		got, err := site.Asset(t.Context(), path, 0)
		require.NoError(t, err, path)
		assert.Equal(t, mediaType, got.GetMediaType(), path)
	}
}

func TestSiteAssetTakesAHEICOrAQuickTimeByTheBrandOfItsBox(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	files := map[string]string{
		"major.heic":      "\x00\x00\x00\x10ftypheic\x00\x00\x00\x00",
		"compatible.heic": "\x00\x00\x00\x18ftypmif1\x00\x00\x00\x00mif1heic",
		"compatible.mov":  "\x00\x00\x00\x14ftypabcd\x00\x00\x00\x00qt  ",
		"bytes.heic":      "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f",
		"bytes.mov":       "\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f",
		"tiff.heic":       "II*\x00\x08\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00",
		"avif.heic":       "\x00\x00\x00\x18ftypavif\x00\x00\x00\x00mif1avif",
		"photo.mov":       "\x00\x00\x00\x18ftypheic\x00\x00\x00\x00mif1heic",
		"clip.heic":       "\x00\x00\x00\x14ftypqt  \x00\x00\x00\x00qt  ",
		"longer.heic":     "\x00\x00\x00\x1cftypmif1\x00\x00\x00\x00mif1heic",
		"uneven.mov":      "\x00\x00\x00\x13ftypqt  \x00\x00\x00\x00qt ",
		"short.mov":       "\x00\x00\x00\x08ftyp",
		"brand.minor.mov": "\x00\x00\x00\x10ftypabcdqt  ",
	}
	for path, data := range files {
		write(t, folder, path, []byte(data))
	}
	site, _ := e.siteIn(t, folder)

	for path, mediaType := range map[string]string{
		"major.heic": "image/heic", "compatible.heic": "image/heic", "compatible.mov": "video/quicktime",
	} {
		got, err := site.Asset(t.Context(), path, 0)
		require.NoError(t, err, path)
		assert.Equal(t, mediaType, got.GetMediaType(), path)
	}
	for _, path := range []string{
		"bytes.heic", "bytes.mov", "tiff.heic", "avif.heic", "photo.mov", "clip.heic", "longer.heic", "uneven.mov", "short.mov",
		"brand.minor.mov",
	} {
		_, err := site.Asset(t.Context(), path, 0)
		require.ErrorIs(t, err, card.ErrUnsupportedMedia, path)
	}
}

func TestSiteDiffGivesTheChangesOfTheWorksite(t *testing.T) {
	e := newEnv(t)
	repo := t.TempDir()
	folder := filepath.Join(repo, "app")
	require.NoError(t, os.Mkdir(folder, 0o700))
	root, dir := resolved(t, repo), resolved(t, folder)
	e.git.EXPECT().Locate(mock.Anything, dir).Return(workspace.State{IsRepo: true, Root: root}, nil)
	e.git.EXPECT().Changes(mock.Anything, dir, []string{"app"}).Return(workspace.ChangedFiles{Files: []workspace.FileChange{
		{Path: "app/main.go", Status: workspace.StatusModified, Added: 2, Removed: 1, Diff: "@@ -1 +1,2 @@"},
		{Path: "lib/util.go", Status: workspace.StatusAdded, Added: 3},
	}}, nil)
	e.git.EXPECT().Changes(mock.Anything, dir, []string{"app/main.go", "app/docs"}).Return(workspace.ChangedFiles{
		Files: []workspace.FileChange{{Path: "app/main.go", Status: workspace.StatusModified, Added: 2, Removed: 1}},
	}, nil)
	site, _ := e.siteIn(t, folder)

	all, err := site.Diff(t.Context())
	require.NoError(t, err)
	some, err := site.Diff(t.Context(), "main.go", "./docs/")
	require.NoError(t, err)
	_, err = site.Diff(t.Context(), "../README.md")

	assert.Equal(t, card.Changes{Files: []card.FileChange{
		{Path: "main.go", Status: workspace.StatusModified, Added: 2, Removed: 1, Diff: "@@ -1 +1,2 @@"},
	}}, all, "the changes of the folder alone, relative to it")
	assert.Equal(t, card.Changes{Files: []card.FileChange{{Path: "main.go", Status: workspace.StatusModified, Added: 2, Removed: 1}}}, some)
	require.ErrorIs(t, err, card.ErrOutsideSite)
}

func TestSiteDiffOfARepositoryGivesAllItsChanges(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	dir := resolved(t, folder)
	e.git.EXPECT().Locate(mock.Anything, dir).Return(workspace.State{IsRepo: true, Root: dir}, nil)
	e.git.EXPECT().Changes(mock.Anything, dir).Return(workspace.ChangedFiles{Files: []workspace.FileChange{
		{Path: "README.md", Status: workspace.StatusUntracked, Added: 1},
	}}, nil)
	site, _ := e.siteIn(t, folder)

	got, err := site.Diff(t.Context())

	require.NoError(t, err)
	assert.Equal(t, card.Changes{Files: []card.FileChange{{Path: "README.md", Status: workspace.StatusUntracked, Added: 1}}}, got)
}

func TestSiteDiffSaysWhenTheChangesAreTruncated(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	dir := resolved(t, folder)
	e.git.EXPECT().Locate(mock.Anything, dir).Return(workspace.State{IsRepo: true, Root: dir}, nil)
	e.git.EXPECT().Changes(mock.Anything, dir).Return(workspace.ChangedFiles{
		Files: []workspace.FileChange{{Path: "a.go", Status: workspace.StatusModified}}, Truncated: true,
	}, nil)
	site, _ := e.siteIn(t, folder)

	got, err := site.Diff(t.Context())

	require.NoError(t, err)
	assert.True(t, got.Truncated)
	assert.Len(t, got.Files, 1)
}

func TestSiteDiffOutsideARepositoryFails(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	e.git.EXPECT().Locate(mock.Anything, resolved(t, folder)).Return(workspace.State{}, nil)
	site, _ := e.siteIn(t, folder)

	_, err := site.Diff(t.Context())

	require.ErrorIs(t, err, workspace.ErrNotARepository)
}

func TestSiteDiffPassesOnTheErrorsOfGit(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	dir := resolved(t, folder)
	e.git.EXPECT().Locate(mock.Anything, dir).Return(workspace.State{}, workspace.ErrGitTimeout).Once()
	e.git.EXPECT().Locate(mock.Anything, dir).Return(workspace.State{IsRepo: true, Root: dir}, nil).Once()
	e.git.EXPECT().Changes(mock.Anything, dir).Return(workspace.ChangedFiles{}, workspace.ErrGitNotFound)
	site, _ := e.siteIn(t, folder)

	_, located := site.Diff(t.Context())
	_, changed := site.Diff(t.Context())

	require.ErrorIs(t, located, workspace.ErrGitTimeout)
	require.ErrorIs(t, changed, workspace.ErrGitNotFound)
}

func TestSiteReadsNothingOnceItsCallIsCancelled(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "plan.md", []byte("# Plan"))
	site, _ := e.siteIn(t, folder)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	_, err := site.Read(ctx, "plan.md", 0)

	require.ErrorIs(t, err, context.Canceled)
}

// pdfNamedPNG is a PDF in a file named as an image: the site copies it, and show_image refuses it
// once copied, as no image.
var pdfNamedPNG = []byte("%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")

// callIn calls tool in the session as its agent would, with input.
func (e *env) callIn(t *testing.T, sessionID string, tool agenttools.Tool, input string) error {
	t.Helper()
	inv := e.invocation(sessionID, tool.Name())
	inv.Input = json.RawMessage(input)
	_, err := tool.Call(t.Context(), inv)
	return err
}

// blobs counts the contents the assets of the user hold.
func (e *env) blobs(t *testing.T) int {
	t.Helper()
	var n int
	require.NoError(t, e.db.QueryRowContext(t.Context(), "SELECT count(*) FROM card_blobs WHERE user_id = ?", e.owner).Scan(&n))
	return n
}

func TestACardRefusedAfterTwoCopiesLeavesNoAsset(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "home.png", pngOf(t, 3, 2))
	write(t, folder, "spec.png", pdfNamedPNG)
	_, sessionID := e.siteIn(t, folder)

	err := e.callIn(t, sessionID, imagecard.New(e.cards),
		`{"title":"Shots","images":[{"path":"home.png"},{"path":"spec.png"}]}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "not an image", "the second image is refused once copied")
	assert.Zero(t, e.assetBytes(t, sessionID), "both copies are deleted")
	assert.Zero(t, e.blobs(t), "with their bytes")
}

func TestACardShownKeepsItsAssets(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	home, menu := pngOf(t, 3, 2), pngOf(t, 2, 3)
	write(t, folder, "home.png", home)
	write(t, folder, "menu.png", menu)
	_, sessionID := e.siteIn(t, folder)

	err := e.callIn(t, sessionID, imagecard.New(e.cards),
		`{"title":"Shots","images":[{"path":"home.png"},{"path":"menu.png"}]}`)

	require.NoError(t, err)
	assert.Equal(t, int64(len(home)+len(menu)), e.assetBytes(t, sessionID))
	assert.Equal(t, 2, e.blobs(t))
}

// shot is a kind that shows the image of its input under the key shot: it copies the image, then
// refuses an input without title.
type shot struct{}

type shotInput struct {
	Path  string `json:"path"`
	Title string `json:"title"`
}

func (shot) Tool() card.Tool {
	return card.Tool{Name: "show_shot", Description: "Shows a shot card.", InputSchema: json.RawMessage(`{"type":"object"}`)}
}

func (shot) Build(ctx context.Context, site card.Site, in shotInput) (card.Draft, error) {
	a, err := site.Asset(ctx, in.Path, 0)
	if err != nil {
		return card.Draft{}, err
	}
	if in.Title == "" {
		return card.Draft{}, card.Invalid("the shot has no title")
	}
	return card.Draft{
		Key: "shot", Title: in.Title, Fallback: in.Title, Assets: []*hubloov1.CardAsset{a},
		Body: card.Body{Image: &hubloov1.ImageCard{Images: []*hubloov1.ImageCardImage{{AssetId: a.GetAssetId()}}}},
	}, nil
}

func TestACardRefusedLeavesTheAssetsOfTheCardItsKeyShowedBefore(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	home := pngOf(t, 3, 2)
	write(t, folder, "home.png", home)
	_, sessionID := e.siteIn(t, folder)
	tool := card.AsTool[shotInput](shot{}, e.cards)
	require.NoError(t, e.callIn(t, sessionID, tool, `{"path":"home.png","title":"Home"}`))
	var shown string
	require.NoError(t, e.db.QueryRowContext(t.Context(), "SELECT asset_id FROM card_assets WHERE session_id = ?", sessionID).
		Scan(&shown))

	err := e.callIn(t, sessionID, tool, `{"path":"home.png"}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Equal(t, int64(len(home)), e.assetBytes(t, sessionID), "the copy of the call alone is deleted")
	var data []byte
	require.NoError(t, e.store.Read(t.Context(), func(ctx context.Context, tx store.Tx) error {
		var err error
		_, data, err = tx.Cards().Asset(ctx, e.owner, sessionID, shown)
		return err
	}))
	assert.Equal(t, home, data, "the card shown keeps its image, the same bytes")
}

func TestACardWhoseShowFailsLeavesNoAsset(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	write(t, folder, "home.png", pngOf(t, 3, 2))
	_, sessionID := e.siteIn(t, folder)
	_, err := e.db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)

	err = e.callIn(t, sessionID, card.AsTool[shotInput](shot{}, e.cards), `{"path":"home.png","title":"Home"}`)

	require.ErrorContains(t, err, "refused")
	assert.Zero(t, e.assetBytes(t, sessionID))
	assert.Zero(t, e.blobs(t))
}

func TestAQuestionShownKeepsItsAssetsWhenItsEndCannotBeStored(t *testing.T) {
	e := newEnv(t)
	folder := t.TempDir()
	home := pngOf(t, 3, 2)
	write(t, folder, "home.png", home)
	_, sessionID := e.siteIn(t, folder)
	tool := annotation.New(e.cards)
	inv := e.invocation(sessionID, tool.Name())
	inv.Input = json.RawMessage(`{"path":"home.png","prompt":"Circle it"}`)
	ctx, cancel := context.WithCancel(t.Context())
	ended := make(chan error, 1)
	go func() {
		_, err := tool.Call(ctx, inv)
		ended <- err
	}()
	require.Eventually(t, func() bool { return len(e.waits.Waiting(sessionID)) == 1 }, waitFor, time.Millisecond)
	_, err := e.db.ExecContext(t.Context(), "CREATE TRIGGER refuse BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'refused'); END")
	require.NoError(t, err)

	cancel()

	select {
	case err := <-ended:
		require.ErrorContains(t, err, "refused")
	case <-time.After(waitFor):
		t.Fatal("the question did not end")
	}
	assert.Equal(t, int64(len(home)), e.assetBytes(t, sessionID), "the card waiting in the conversation keeps its image")
}

func TestADiscardThatFailsIsLoggedAndTheAgentReadsWhyItsCardWasRefused(t *testing.T) {
	var logs syncBuffer
	e := newEnvLogged(t, sqlitetest.Open(t), fakeMachine{}, zerolog.New(&logs))
	folder := t.TempDir()
	home := pngOf(t, 3, 2)
	write(t, folder, "home.png", home)
	_, sessionID := e.siteIn(t, folder)
	_, err := e.db.ExecContext(t.Context(), "CREATE TRIGGER keep BEFORE DELETE ON card_assets BEGIN SELECT RAISE(ABORT, 'kept'); END")
	require.NoError(t, err)

	err = e.callIn(t, sessionID, card.AsTool[shotInput](shot{}, e.cards), `{"path":"home.png"}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.NotContains(t, err.Error(), "kept")
	assert.Equal(t, int64(len(home)), e.assetBytes(t, sessionID), "the copy stays counted")
	assert.Contains(t, logs.String(), "delete the assets of a card not shown")
}
