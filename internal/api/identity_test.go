package api_test

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"

	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/identity/local"
	identitymocks "github.com/hubloo/hubloo/internal/identity/mocks"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
)

func TestARouteOfAUserActsForTheUserOfTheRequest(t *testing.T) {
	users := identitymocks.NewIdentity(t)
	users.EXPECT().UserID(mock.Anything).Return("usr_other", nil).Once()
	index := searchmocks.NewSearchIndex(t)
	index.EXPECT().Search(mock.Anything, "usr_other", "x", 0).Return(nil, nil)

	rec := searchRequest(t, index, users, "/v1/search?query=x", "")

	assert.Equal(t, http.StatusOK, rec.Code)
}

func TestARequestWithoutAUserIsUnauthenticated(t *testing.T) {
	var logs bytes.Buffer

	rec := searchRequestLogged(t, searchmocks.NewSearchIndex(t), local.New(identity.FixedUser("")),
		"/v1/search?query=x", "", zerolog.New(&logs).Level(zerolog.InfoLevel))

	assert.Equal(t, http.StatusUnauthorized, rec.Code)
	assert.Equal(t, "UNAUTHENTICATED", errorCode(t, rec))
	assert.Empty(t, logs.String())
}

func TestAFailureToFindTheUserIsAnswered(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
		code   string
		logged bool
	}{
		{err: fmt.Errorf("find: %w: %w", identity.ErrUnauthenticated, context.Canceled), status: 499, code: "CANCELLED"},
		{err: context.DeadlineExceeded, status: http.StatusGatewayTimeout, code: "DEADLINE_EXCEEDED"},
		{err: errors.New("disk"), status: http.StatusInternalServerError, code: "INTERNAL", logged: true},
		{err: fmt.Errorf("read the body: %w", identity.ErrBodyTooLarge), status: http.StatusRequestEntityTooLarge, code: "PAYLOAD_TOO_LARGE"},
	} {
		users := identitymocks.NewIdentity(t)
		users.EXPECT().UserID(mock.Anything).Return("", tc.err)
		var logs bytes.Buffer

		rec := searchRequestLogged(t, searchmocks.NewSearchIndex(t), users, "/v1/search?query=x", "",
			zerolog.New(&logs).Level(zerolog.InfoLevel))

		assert.Equal(t, tc.status, rec.Code, tc.err)
		assert.Equal(t, tc.code, errorCode(t, rec), tc.err)
		assert.Equal(t, tc.logged, logs.Len() > 0, tc.err)
	}
}
