package api

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/identity"
)

// assetCache lets the app keep an asset for good: the id of an asset names its bytes once and for all.
const assetCache = "private, max-age=31536000, immutable"

// handleAsset serves the bytes of an asset of a card, as their media type, to the user who owns the
// session. An asset of another user is not found. The bytes are never opened by the browser as
// anything else, and a document they hold, an SVG, runs nothing.
func handleAsset(cards card.Repository, enc encoder) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		userID, err := identity.UserFrom(r.Context())
		if err != nil {
			enc.unauthenticated(w, r)
			return
		}
		asset, data, err := cards.Asset(r.Context(), userID, r.PathValue("session_id"), r.PathValue("asset_id"))
		if err != nil {
			if errors.Is(err, card.ErrCardNotFound) {
				enc.error(w, r, http.StatusNotFound, card.ErrCardNotFound.Error(), "the session has no such asset")
				return
			}
			enc.failure(w, r, err, "read an asset")
			return
		}
		header := w.Header()
		header.Set("Content-Type", asset.MediaType)
		header.Set("Content-Length", strconv.Itoa(len(data)))
		header.Set("Cache-Control", assetCache)
		header.Set("X-Content-Type-Options", "nosniff")
		header.Set("Content-Security-Policy", "default-src 'none'; sandbox")
		if _, err := w.Write(data); err != nil { //nolint:gosec // bytes served under their media type, nosniff and a sandbox CSP, never a page
			enc.log.Debug().Err(err).Msg("write an asset")
		}
	})
}
