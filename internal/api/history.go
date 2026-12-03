package api

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/importer"
)

// The codes of why an import stopped early.
const (
	importCancelled  = "CANCELLED"
	importUnreadable = "HISTORY_UNREADABLE"
)

// historyRoutes serve the routes of HistoryService, for the user the request acts for: the user of
// the Unix socket alone, whose account keeps the history of the terminal.
type historyRoutes struct {
	imports importer.Service
	enc     encoder
}

// register serves the routes on mux once users resolved the user of each request, and returns
// their patterns.
func (h historyRoutes) register(mux *http.ServeMux, users identity.Identity) []string {
	patterns := map[string]http.HandlerFunc{
		"GET /v1/history/settings":   h.getSettings,
		"PATCH /v1/history/settings": h.updateSettings,
		"GET /v1/history/progress":   h.getProgress,
	}
	served := make([]string, 0, len(patterns))
	for pattern, handler := range patterns {
		mux.Handle(pattern, authenticated(users, h.enc, handler))
		served = append(served, pattern)
	}
	return served
}

// user returns the user authenticated put in the context of the request, having answered the
// request when there is none, or when the handler of the socket did not mark it local.
func (h historyRoutes) user(w http.ResponseWriter, r *http.Request) (string, bool) {
	userID, err := identity.UserFrom(r.Context())
	if err != nil {
		h.enc.unauthenticated(w, r)
		return "", false
	}
	if !identity.IsLocal(r.Context()) {
		h.denied(w, r, "PERMISSION_DENIED")
		return "", false
	}
	return userID, true
}

// denied answers, with code, a request of a user the history of the terminal is not imported for.
func (h historyRoutes) denied(w http.ResponseWriter, r *http.Request, code string) {
	h.enc.error(w, r, http.StatusForbidden, code, "the history of the terminal is imported for the user of the machine alone")
}

func (h historyRoutes) getSettings(w http.ResponseWriter, r *http.Request) {
	userID, ok := h.user(w, r)
	if !ok {
		return
	}
	settings, err := h.imports.Settings(r.Context(), userID)
	if errors.Is(err, importer.ErrNotOwner) {
		h.denied(w, r, importer.ErrNotOwner.Error())
		return
	}
	if err != nil {
		h.enc.log.Error().Err(err).Msg("read the import settings")
		h.enc.error(w, r, http.StatusInternalServerError, "INTERNAL", "the settings cannot be read")
		return
	}
	h.enc.message(w, r, http.StatusOK, &hubloov1.GetImportSettingsResponse{Settings: importSettings(settings)})
}

func (h historyRoutes) updateSettings(w http.ResponseWriter, r *http.Request) {
	userID, ok := h.user(w, r)
	if !ok {
		return
	}
	var req hubloov1.UpdateImportSettingsRequest
	if err := decode(r, &req); err != nil {
		h.enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "the body is not an UpdateImportSettingsRequest")
		return
	}
	change := importer.SettingsChange{ImportExisting: req.ImportExisting, AutoImport: req.AutoImport}
	// The import it may start outlives the request.
	settings, err := h.imports.UpdateSettings(context.WithoutCancel(r.Context()), userID, change)
	if errors.Is(err, importer.ErrNotOwner) {
		h.denied(w, r, importer.ErrNotOwner.Error())
		return
	}
	if err != nil {
		h.enc.log.Error().Err(err).Msg("change the import settings")
		h.enc.error(w, r, http.StatusInternalServerError, "INTERNAL", "the settings cannot be changed")
		return
	}
	h.enc.message(w, r, http.StatusOK, &hubloov1.UpdateImportSettingsResponse{Settings: importSettings(settings)})
}

func (h historyRoutes) getProgress(w http.ResponseWriter, r *http.Request) {
	userID, ok := h.user(w, r)
	if !ok {
		return
	}
	resp := &hubloov1.GetImportProgressResponse{}
	if status, found := h.imports.Progress(userID); found {
		resp.Progress = &hubloov1.ImportProgress{
			Running:  status.Running,
			Total:    int32(status.Progress.Total),    //nolint:gosec // a count of conversations
			Done:     int32(status.Progress.Done),     //nolint:gosec // a count of conversations
			Imported: int32(status.Progress.Imported), //nolint:gosec // a count of conversations
			Failed:   int32(status.Progress.Failed),   //nolint:gosec // a count of conversations
			Skipped:  int32(status.Progress.Skipped),  //nolint:gosec // a count of conversations
			Error:    stopCode(status.Err),
		}
	}
	h.enc.message(w, r, http.StatusOK, resp)
}

// stopCode is the stable code of why an import stopped early, empty when it did not.
func stopCode(err error) string {
	switch {
	case err == nil:
		return ""
	case errors.Is(err, history.ErrImporterClosed):
		return history.ErrImporterClosed.Error()
	case errors.Is(err, context.Canceled):
		return importCancelled
	default:
		return importUnreadable
	}
}

func importSettings(s importer.Settings) *hubloov1.ImportSettings {
	out := &hubloov1.ImportSettings{ImportExisting: s.ImportExisting, AutoImport: s.AutoImport}
	if !s.ExistingImportedAt.IsZero() {
		out.ExistingImportTime = timestamppb.New(s.ExistingImportedAt)
	}
	return out
}

// decode reads the body of r into msg, in protobuf when its type says so, in JSON otherwise. A JSON
// field the message does not have is refused: the settings it names would stay as they are while
// the request answers that they changed. The app speaks protobuf, which a newer app may extend.
func decode(r *http.Request, msg proto.Message) error {
	body, err := io.ReadAll(io.LimitReader(r.Body, maxBody))
	if err != nil {
		return err //nolint:wrapcheck // the caller answers any failure the same
	}
	if strings.Contains(r.Header.Get("Content-Type"), ContentTypeProtobuf) {
		return proto.Unmarshal(body, msg) //nolint:wrapcheck // the caller answers any failure the same
	}
	if len(body) == 0 {
		return nil
	}
	return protojson.Unmarshal(body, msg) //nolint:wrapcheck // idem
}
