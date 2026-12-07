package sessionservice

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"image"
	_ "image/gif"  // registers the GIF format with image.DecodeConfig
	_ "image/jpeg" // registers the JPEG format with image.DecodeConfig
	_ "image/png"  // registers the PNG format with image.DecodeConfig
	"io"
	"io/fs"
	"math"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"

	_ "golang.org/x/image/webp" // registers the WebP format with image.DecodeConfig

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/workspace"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// mediaTypes are the media types of the assets the app draws.
var mediaTypes = map[string]bool{
	"image/png": true, "image/jpeg": true, "image/heic": true, "image/gif": true, "image/webp": true,
	"image/svg+xml": true, "application/pdf": true, "video/mp4": true, "video/quicktime": true,
	"font/ttf": true, "font/otf": true, "font/woff2": true,
}

// The media types the sniffing of net/http cannot tell: it reads HEIC and QuickTime as bytes, and
// SVG as text.
const (
	mediaHEIC      = "image/heic"
	mediaQuickTime = "video/quicktime"
	mediaSVG       = "image/svg+xml"
)

// byExtension are the media types the sniffing cannot tell, by the extension of their files.
var byExtension = map[string]string{".heic": mediaHEIC, ".mov": mediaQuickTime, ".svg": mediaSVG}

// brands are the brands the ftyp box of a HEIC image or a QuickTime video names, its major brand
// or a compatible one: HEIC is a HEIF image coded in HEVC, which the generic HEIF brand (mif1)
// alone does not tell, as an AVIF image carries it too.
var brands = map[string][]string{
	mediaHEIC:      {"heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs"},
	mediaQuickTime: {"qt  "},
}

// site is the worksite of a session as its cards read it: the folder its agent works in, which
// holds every path it is given.
type site struct {
	cards             *cards
	userID, sessionID string
	// folder is the folder the agent of the session works in, as the session names it.
	folder string
}

func (s *site) Read(ctx context.Context, path string, limit int64) ([]byte, error) {
	return s.read(ctx, path, capped(card.MaxReadBytes, limit))
}

func (s *site) Asset(ctx context.Context, path string, limit int64) (*hubloov1.CardAsset, error) {
	data, err := s.read(ctx, path, capped(card.MaxAssetBytes, limit))
	if err != nil {
		return nil, err
	}
	mediaType, err := mediaTypeOf(path, data)
	if err != nil {
		return nil, err
	}
	assetID, err := id.New("ast")
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the kit
	}
	sum := sha256.Sum256(data)
	a := card.Asset{
		ID: assetID, MediaType: mediaType, Name: filepath.Base(path), SHA256: hex.EncodeToString(sum[:]),
		Size: int64(len(data)),
	}
	a.Width, a.Height = dimensions(data)
	most := s.cards.sessionAssetBytes
	err = s.cards.journal.store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		used, err := tx.Cards().AssetBytes(ctx, s.userID, s.sessionID)
		if err != nil {
			return err //nolint:wrapcheck // the error of the repository
		}
		if used+a.Size > most {
			return fmt.Errorf("%w: the assets of the session would weigh more than %d bytes", card.ErrAssetTooLarge, most)
		}
		return tx.Cards().PutAsset(ctx, s.userID, s.sessionID, a, data) //nolint:wrapcheck // the error of the repository
	})
	if err != nil {
		return nil, err //nolint:wrapcheck // the error of the unit of work
	}
	return &hubloov1.CardAsset{
		AssetId: a.ID, MediaType: a.MediaType, SizeBytes: a.Size, Width: a.Width, Height: a.Height, Name: a.Name,
	}, nil
}

// Diff gives the changes of the folder of the worksite, which may lie deep in its repository: the
// paths it is given and the paths of the changes are relative to the folder, as for Read, while
// the unified diff of each names its files from the root of the repository, as git writes it.
func (s *site) Diff(ctx context.Context, paths ...string) (card.Changes, error) {
	var none card.Changes
	for _, p := range paths {
		if !filepath.IsLocal(p) {
			return none, outside(p)
		}
	}
	root, err := s.root()
	if err != nil {
		return none, err
	}
	located, err := s.cards.git.Locate(ctx, root)
	if err != nil {
		return none, err //nolint:wrapcheck // the error of git, which says what failed
	}
	if !located.IsRepo {
		return none, fmt.Errorf("read the changes of the worksite: %w", workspace.ErrNotARepository)
	}
	prefix, err := filepath.Rel(located.Root, root)
	if err != nil || !filepath.IsLocal(prefix) {
		return none, fmt.Errorf("place the worksite in its repository: %w", workspace.ErrNotARepository)
	}
	spec := make([]string, 0, len(paths))
	for _, p := range paths {
		spec = append(spec, filepath.ToSlash(filepath.Join(prefix, p)))
	}
	prefix = filepath.ToSlash(prefix)
	if len(spec) == 0 && prefix != "." {
		spec = append(spec, prefix)
	}
	changed, err := s.cards.git.Changes(ctx, root, spec...)
	if err != nil {
		return none, err //nolint:wrapcheck // the error of git, which says what failed
	}
	out := card.Changes{Files: make([]card.FileChange, 0, len(changed.Files)), Truncated: changed.Truncated}
	for _, c := range changed.Files {
		rel, ok := c.Path, true
		if prefix != "." {
			rel, ok = strings.CutPrefix(c.Path, prefix+"/")
		}
		if !ok {
			continue
		}
		out.Files = append(out.Files, card.FileChange{Path: rel, Status: c.Status, Added: c.Added, Removed: c.Removed, Diff: c.Diff})
	}
	return out, nil
}

// read returns the content of the file at path, of at most most bytes.
func (s *site) read(ctx context.Context, path string, most int64) ([]byte, error) {
	if err := ctx.Err(); err != nil {
		return nil, fmt.Errorf("read the file: %w", err)
	}
	f, size, err := s.open(path)
	if err != nil {
		return nil, err
	}
	defer func() { _ = f.Close() }()
	if size > most {
		return nil, tooLarge(size, most)
	}
	// The file may grow between its size and its read.
	data, err := io.ReadAll(io.LimitReader(f, most+1))
	if err != nil {
		return nil, fmt.Errorf("read the file: %w", err)
	}
	if int64(len(data)) > most {
		return nil, tooLarge(int64(len(data)), most)
	}
	return data, nil
}

// open opens the regular file at path in the worksite and returns its size. It opens through an
// os.Root of the folder, which refuses at the open itself a path that leaves it, an absolute link
// included wherever it points: a link swapped meanwhile cannot lead out. The open never blocks, so
// that a named pipe cannot hold the call, and anything but a regular file is refused.
func (s *site) open(path string) (*os.File, int64, error) {
	if !filepath.IsLocal(path) {
		return nil, 0, outside(path)
	}
	// An empty folder would read the paths from the folder of the service.
	if !filepath.IsAbs(s.folder) {
		return nil, 0, errors.New("the session works in no folder")
	}
	root, err := os.OpenRoot(s.folder)
	if err != nil {
		return nil, 0, fmt.Errorf("open the worksite: %w", err)
	}
	defer func() { _ = root.Close() }()
	// The path is read as it is written, as IsLocal reads it: a folder that is not there may come
	// before a "..".
	f, err := root.OpenFile(filepath.Clean(path), os.O_RDONLY|syscall.O_NONBLOCK, 0)
	switch {
	case escapes(err):
		return nil, 0, outside(path)
	case errors.Is(err, fs.ErrNotExist):
		return nil, 0, fmt.Errorf("%w: no file %q in the worksite", agenttools.ErrInvalidInput, path)
	case err != nil:
		return nil, 0, fmt.Errorf("open the file: %w", err)
	}
	info, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, 0, fmt.Errorf("read the file: %w", err)
	}
	if !info.Mode().IsRegular() {
		_ = f.Close()
		return nil, 0, fmt.Errorf("%w: %q is not a file", agenttools.ErrInvalidInput, path)
	}
	return f, info.Size(), nil
}

// escapes tells whether err is how an os.Root refuses a path that leaves it, an error os does not
// export.
func escapes(err error) bool {
	var pathErr *fs.PathError
	return errors.As(err, &pathErr) && pathErr.Err.Error() == "path escapes from parent"
}

// root returns the folder of the worksite through its symbolic links, as git names it too.
func (s *site) root() (string, error) {
	// An empty folder would read the paths from the folder of the service.
	if !filepath.IsAbs(s.folder) {
		return "", errors.New("the session works in no folder")
	}
	root, err := filepath.EvalSymlinks(s.folder)
	if err != nil {
		return "", fmt.Errorf("open the worksite: %w", err)
	}
	return root, nil
}

// capped is the cap of a read whose base caps it at most and whose kind asks for limit: a limit
// lowers the cap of the base, never raises it.
func capped(most, limit int64) int64 {
	if limit > 0 && limit < most {
		return limit
	}
	return most
}

func outside(path string) error {
	return fmt.Errorf("%w: %q leaves the worksite", card.ErrOutsideSite, path)
}

func tooLarge(size, most int64) error {
	return fmt.Errorf("%w: the file weighs %d bytes, past %d", card.ErrAssetTooLarge, size, most)
}

// mediaTypeOf returns the media type of the file at path whose content is data, among those the
// app draws: the one the sniffing tells, else, for a type the sniffing cannot tell, the one its
// extension names, when its content proves it: an SVG is an XML document whose root is svg, never
// a page of HTML that holds one, and a HEIC image or a QuickTime video opens with an ftyp box that
// names a brand of its type, never bytes of any kind under its name.
func mediaTypeOf(path string, data []byte) (string, error) {
	sniffed, _, err := mime.ParseMediaType(http.DetectContentType(data))
	if err == nil && mediaTypes[sniffed] {
		return sniffed, nil
	}
	named := byExtension[strings.ToLower(filepath.Ext(path))]
	switch {
	case named == mediaSVG && (sniffed == "text/xml" || sniffed == "text/plain") && isSVG(data):
		return named, nil
	case (named == mediaHEIC || named == mediaQuickTime) && sniffed == "application/octet-stream" &&
		hasBrand(data, brands[named]):
		return named, nil
	}
	return "", fmt.Errorf("%w: %s", card.ErrUnsupportedMedia, sniffed)
}

// hasBrand tells whether data opens with the ftyp box of an ISO base media file, whole within
// data, whose major brand or one of whose compatible brands is among want.
func hasBrand(data []byte, want []string) bool {
	const head = 16 // the size, the type, the major brand and the minor version
	if len(data) < head || string(data[4:8]) != "ftyp" {
		return false
	}
	size := int(data[0])<<24 | int(data[1])<<16 | int(data[2])<<8 | int(data[3])
	if size < head || size > len(data) || size%4 != 0 {
		return false
	}
	if slices.Contains(want, string(data[8:12])) {
		return true
	}
	for at := head; at < size; at += 4 {
		if slices.Contains(want, string(data[at:at+4])) {
			return true
		}
	}
	return false
}

// isSVG tells whether data is a well-formed XML document whose root element is svg.
func isSVG(data []byte) bool {
	d := xml.NewDecoder(bytes.NewReader(data))
	root := ""
	for {
		tok, err := d.Token()
		if errors.Is(err, io.EOF) {
			return root == "svg"
		}
		if err != nil {
			return false
		}
		if start, ok := tok.(xml.StartElement); ok && root == "" {
			if root = start.Name.Local; root != "svg" {
				return false
			}
		}
	}
}

// dimensions returns the size in pixels of an image the service decodes (PNG, JPEG, GIF, WebP),
// zero for any other file.
func dimensions(data []byte) (width, height int32) {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return 0, 0
	}
	if cfg.Width < 0 || cfg.Width > math.MaxInt32 || cfg.Height < 0 || cfg.Height > math.MaxInt32 {
		return 0, 0
	}
	return int32(cfg.Width), int32(cfg.Height)
}
