package api

import (
	"errors"
	"net/http"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/project"
)

// handleListProjects serves GET /v1/projects: the projects of the user of the request.
func handleListProjects(projects project.ProjectRepository, enc encoder) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		userID, err := identity.UserFrom(r.Context())
		if err != nil {
			enc.unauthenticated(w, r)
			return
		}
		listed, err := projects.List(r.Context(), userID)
		if err != nil {
			enc.failure(w, r, err, "list the projects")
			return
		}
		enc.message(w, r, http.StatusOK, &hubloov1.ListProjectsResponse{Projects: listed})
	}
}

// handleGetProject serves GET /v1/projects/{project_id}: a project of the user of the request.
func handleGetProject(projects project.ProjectRepository, enc encoder) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		userID, err := identity.UserFrom(r.Context())
		if err != nil {
			enc.unauthenticated(w, r)
			return
		}
		got, err := projects.Get(r.Context(), userID, r.PathValue("project_id"))
		switch {
		case errors.Is(err, project.ErrNotFound):
			enc.error(w, r, http.StatusNotFound, project.ErrNotFound.Error(), "no such project")
		case err != nil:
			enc.failure(w, r, err, "read the project")
		default:
			enc.message(w, r, http.StatusOK, &hubloov1.GetProjectResponse{Project: got})
		}
	}
}

// handleInspectFolder serves GET /v1/folders/inspect?path=…: what a folder of the machine is.
func handleInspectFolder(folders project.FolderInspector, enc encoder) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if _, err := identity.UserFrom(r.Context()); err != nil {
			enc.unauthenticated(w, r)
			return
		}
		got, err := folders.Inspect(r.Context(), r.URL.Query().Get("path"))
		switch {
		case errors.Is(err, project.ErrRelativeFolder):
			enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "the path of the folder must be absolute")
		case err != nil:
			enc.failure(w, r, err, "inspect the folder")
		default:
			enc.message(w, r, http.StatusOK, got)
		}
	}
}
