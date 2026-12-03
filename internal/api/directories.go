package api

import (
	"errors"
	"net/http"

	"github.com/hubloo/hubloo/internal/directory"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// handleListDirectories answers the directories inside the directory the query names, the home of
// the account of the service when it names none. It serves any user identified: the disk is the
// machine's, shared by everyone it serves. A refusal carries the code of its domain error.
func handleListDirectories(disk directory.Disk, enc encoder) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		listing, err := disk.List(r.Context(), r.URL.Query().Get("path"))
		switch {
		case err == nil:
		case errors.Is(err, directory.ErrInvalidPath):
			enc.error(w, r, http.StatusBadRequest, directory.ErrInvalidPath.Error(), "path is not an absolute and clean path")
			return
		case errors.Is(err, directory.ErrNotDirectory):
			enc.error(w, r, http.StatusBadRequest, directory.ErrNotDirectory.Error(), "path is not a directory")
			return
		case errors.Is(err, directory.ErrNotFound):
			enc.error(w, r, http.StatusNotFound, directory.ErrNotFound.Error(), "no directory at path")
			return
		case errors.Is(err, directory.ErrPermissionDenied):
			enc.error(w, r, http.StatusForbidden, directory.ErrPermissionDenied.Error(), "the service may not read the directory")
			return
		default:
			enc.failure(w, r, err, "list a directory")
			return
		}
		resp := &hubloov1.ListDirectoriesResponse{
			Path:        listing.Path,
			Directories: make([]*hubloov1.Directory, 0, len(listing.Directories)),
		}
		for _, d := range listing.Directories {
			resp.Directories = append(resp.Directories, &hubloov1.Directory{Name: d.Name, Path: d.Path})
		}
		enc.message(w, r, http.StatusOK, resp)
	}
}
