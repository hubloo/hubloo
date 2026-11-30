package api

import (
	"errors"
	"net/http"
	"strconv"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/search"
)

// handleSearch serves GET /v1/search.
func handleSearch(index search.SearchIndex, enc encoder) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		params := r.URL.Query()
		limit := 0
		if raw := params.Get("limit"); raw != "" {
			parsed, err := strconv.ParseInt(raw, 10, 32)
			if err != nil || parsed < 0 {
				enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "limit is not a number of 0 or more")
				return
			}
			limit = int(parsed)
		}
		userID, err := identity.UserFrom(r.Context())
		if err != nil {
			enc.unauthenticated(w, r)
			return
		}
		hits, err := index.Search(r.Context(), userID, params.Get("query"), limit)
		switch {
		case errors.Is(err, search.ErrQueryTooLong):
			enc.error(w, r, http.StatusBadRequest, search.ErrQueryTooLong.Error(),
				"the query is longer than "+strconv.Itoa(search.MaxQueryLength)+" characters")
		case err != nil:
			enc.failure(w, r, err, "search")
		default:
			enc.message(w, r, http.StatusOK, &hubloov1.SearchResponse{Hits: hits})
		}
	}
}
