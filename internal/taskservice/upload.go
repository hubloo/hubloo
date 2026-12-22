package taskservice

import (
	"context"
	"io"
	"mime"
	"path"
	"path/filepath"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
)

// mediaTypes are the media types of the files the system may not know.
var mediaTypes = map[string]string{
	".md": "text/markdown", ".heic": "image/heic", ".webp": "image/webp",
	".mp4": "video/mp4", ".mov": "video/quicktime", ".m4v": "video/x-m4v", ".webm": "video/webm",
}

// mediaType returns the media type of a file by its name.
func mediaType(name string) string {
	ext := strings.ToLower(filepath.Ext(name))
	if known, ok := mediaTypes[ext]; ok {
		return known
	}
	parsed, _, err := mime.ParseMediaType(mime.TypeByExtension(ext))
	if err != nil {
		return "application/octet-stream"
	}
	return parsed
}

// kindOf returns what a file of a media type is.
func kindOf(mediaType string) hubloov1.ArtefactKind {
	switch general, _, _ := strings.Cut(mediaType, "/"); general {
	case "image":
		return hubloov1.ArtefactKind_ARTEFACT_KIND_IMAGE
	case "video":
		return hubloov1.ArtefactKind_ARTEFACT_KIND_VIDEO
	default:
		return hubloov1.ArtefactKind_ARTEFACT_KIND_FILE
	}
}

// bounded reads r, failing with ErrFileTooLarge past left bytes.
type bounded struct {
	r    io.Reader
	left int64
}

func (b *bounded) Read(p []byte) (int, error) {
	n, err := b.r.Read(p)
	if b.left -= int64(n); b.left < 0 {
		return 0, ErrFileTooLarge
	}
	return n, err //nolint:wrapcheck // io.EOF must stay itself
}

// AddFile writes the file before the unit of work, which its bytes would hold open: a failure of
// the unit of work, or the repeat of a command, deletes it again.
func (s *service) AddFile(ctx context.Context, userID string, upload Upload, r io.Reader) (*hubloov1.Artefact, error) {
	name, err := checkName("name of the file", path.Base(filepath.ToSlash(upload.Name)))
	if err != nil {
		return nil, err
	}
	var top string
	if err := s.read(ctx, userID, func(w *work) error {
		tree, _, err := w.tree(upload.TaskID)
		if err != nil {
			return err
		}
		top = tree.Top(upload.TaskID).GetId()
		return nil
	}); err != nil {
		return nil, err
	}
	written, err := s.files.Write(ctx, top, name, &bounded{r: r, left: MaxFile})
	if err != nil {
		return nil, err //nolint:wrapcheck // says what failed
	}
	media := mediaType(name)
	added, kept, err := s.addArtefact(ctx, userID, upload.TaskID, upload.CommandID, task.NewArtefact{
		Kind: kindOf(media), Name: name, File: written.Name, MediaType: media, Size: written.Size,
	}, nil)
	if !kept {
		s.discard(written)
	}
	return added, err
}

// discard deletes a file no artefact names; one it cannot is left for the sweep of the next start.
func (s *service) discard(written task.File) {
	if err := s.files.Remove(written.Name); err != nil {
		s.log.Warn().Err(err).Msg("remove a file no artefact names")
	}
}
