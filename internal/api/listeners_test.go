package api_test

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/admin"
	adminmocks "github.com/hubloo/hubloo/internal/admin/mocks"
	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/card"
	cardmocks "github.com/hubloo/hubloo/internal/card/mocks"
	"github.com/hubloo/hubloo/internal/directory"
	directorymocks "github.com/hubloo/hubloo/internal/directory/mocks"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/importer"
	importermocks "github.com/hubloo/hubloo/internal/importer/mocks"
	"github.com/hubloo/hubloo/internal/inspector"
	inspectormocks "github.com/hubloo/hubloo/internal/inspector/mocks"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/machine/mocks"
	"github.com/hubloo/hubloo/internal/module"
	modulemocks "github.com/hubloo/hubloo/internal/module/mocks"
	"github.com/hubloo/hubloo/internal/pairing"
	pairingmocks "github.com/hubloo/hubloo/internal/pairing/mocks"
	"github.com/hubloo/hubloo/internal/project"
	projectmocks "github.com/hubloo/hubloo/internal/project/mocks"
	"github.com/hubloo/hubloo/internal/search"
	searchmocks "github.com/hubloo/hubloo/internal/search/mocks"
	"github.com/hubloo/hubloo/internal/sessionservice"
	sessionmocks "github.com/hubloo/hubloo/internal/sessionservice/mocks"
	"github.com/hubloo/hubloo/internal/stream"
	streammocks "github.com/hubloo/hubloo/internal/stream/mocks"
	"github.com/hubloo/hubloo/internal/taskrunservice"
	runmocks "github.com/hubloo/hubloo/internal/taskrunservice/mocks"
	"github.com/hubloo/hubloo/internal/taskservice"
	taskmocks "github.com/hubloo/hubloo/internal/taskservice/mocks"
	"github.com/hubloo/hubloo/internal/tool"
	toolmocks "github.com/hubloo/hubloo/internal/tool/mocks"
	"github.com/hubloo/hubloo/internal/user"
	usermocks "github.com/hubloo/hubloo/internal/user/mocks"
)

// person is the user the network identity of these tests resolves for a valid signature.
const person = "usr_person"

// signedIdentity stands for the signed identity of the network: a request without a signature, or
// with one that does not verify, acts for nobody; a valid one acts for person.
type signedIdentity struct{}

const validSignature = "hubloo=:valid:"

func (signedIdentity) UserID(r *http.Request) (string, error) {
	switch r.Header.Get("Signature") {
	case "":
		return "", fmt.Errorf("%w: no signature", identity.ErrUnauthenticated)
	case validSignature:
		return person, nil
	default:
		return "", fmt.Errorf("%w: the signature does not verify", identity.ErrUnauthenticated)
	}
}

// generations is a stream whose generation the network handler may take, and that serves nothing.
func generations(t *testing.T) *streammocks.Stream {
	t.Helper()
	events := streammocks.NewStream(t)
	events.EXPECT().Generation().Return(0).Maybe()
	return events
}

// orderedIdentity is signedIdentity that fails unless the generation of the stream was taken
// before it resolves anyone.
type orderedIdentity struct{ events *streammocks.Stream }

func (o orderedIdentity) UserID(r *http.Request) (string, error) {
	if _, taken := stream.GenerationFrom(r.Context()); !taken {
		return "", errors.New("the generation was not taken first")
	}
	return signedIdentity{}.UserID(r)
}

// networkHandler is the network handler over mocks that expect nothing: a request that reaches any
// of them fails the test. machines answers the machine.
func networkHandler(t *testing.T, pending bool, machines machine.MachineService) http.Handler {
	t.Helper()
	pairings := pairingmocks.NewPairing(t)
	pairings.EXPECT().Pending().Return(pending).Maybe()
	routes := api.NewHandler(machines, toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t), identity.Resolved(),
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t),
		inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	return api.NewNetworkHandler(signedIdentity{}, pairings, generations(t), routes, zerolog.Nop())
}

var parameter = regexp.MustCompile(`\{[a-z_]+\}`)

// routeRequest returns a request of route, its parameters filled, with the signature given.
func routeRequest(t *testing.T, route api.Route, signature string) *http.Request {
	t.Helper()
	r := httptest.NewRequestWithContext(t.Context(), route.Method, parameter.ReplaceAllString(route.Path, "x1"), nil)
	if signature != "" {
		r.Header.Set("Signature", signature)
	}
	return r
}

// requireUnauthenticated fails unless rec is the envelope of UNAUTHENTICATED alone: no version, no
// name of machine, no header but its type and, for a pairing refused, the close of the connection.
func requireUnauthenticated(t *testing.T, rec *httptest.ResponseRecorder, what string) {
	t.Helper()
	require.Equal(t, http.StatusUnauthorized, rec.Code, what)
	var body map[string]any
	require.NoError(t, json.Unmarshal(rec.Body.Bytes(), &body), what)
	assert.Equal(t, "UNAUTHENTICATED", body["code"], what)
	assert.ElementsMatch(t, []string{"code", "message"}, keys(body), what)
	for name, values := range rec.Header() {
		if name == "Connection" {
			assert.Equal(t, []string{"close"}, values, what)
			continue
		}
		assert.Equal(t, "Content-Type", name, what)
	}
	assert.NotContains(t, rec.Body.String(), "dev", what)
	assert.NotContains(t, rec.Body.String(), "studio", what)
}

func keys(m map[string]any) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	return out
}

func TestTheNetworkServesTheHealthAndTheMachineToASignedRequest(t *testing.T) {
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil)
	handler := networkHandler(t, false, machines)

	for _, path := range []string{"/v1/health", "/v1/machine"} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: path}, validSignature))

		assert.Equal(t, http.StatusOK, rec.Code, path)
	}
}

func TestThePairingAnswersAsAnyUnsignedRequestWhileNoCodeIsPending(t *testing.T) {
	for _, signature := range []string{"", "hubloo=:forged:", validSignature} {
		rec := httptest.NewRecorder()

		networkHandler(t, false, mocks.NewMachineService(t)).ServeHTTP(rec,
			routeRequest(t, api.Route{Method: http.MethodPost, Path: "/v1/pair"}, signature))

		requireUnauthenticated(t, rec, signature)
		assert.Equal(t, "close", rec.Header().Get("Connection"), signature)
	}
}

// recorder is the routes of a listener that record the context of the request they serve.
type recorder struct {
	ctx context.Context
}

func (rec *recorder) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	rec.ctx = r.Context()
	w.WriteHeader(http.StatusTeapot)
}

func TestTheRoutesOfTheNetworkActForThePersonAndAreNeverLocal(t *testing.T) {
	routes := &recorder{}
	handler := api.NewNetworkHandler(signedIdentity{}, pairingmocks.NewPairing(t), generations(t), routes, zerolog.Nop())
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: "/v1/sessions"}, validSignature))

	require.Equal(t, http.StatusTeapot, rec.Code)
	got, err := identity.UserFrom(routes.ctx)
	require.NoError(t, err)
	assert.Equal(t, person, got)
	assert.False(t, identity.IsLocal(routes.ctx))
}

// failingIdentity fails to resolve anyone.
type failingIdentity struct{ err error }

func (f failingIdentity) UserID(*http.Request) (string, error) { return "", f.err }

func TestTheNetworkAnswersAFailureToResolveThePerson(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
	}{
		{err: context.Canceled, status: 499},
		{err: errors.New("disk"), status: http.StatusInternalServerError},
		{err: identity.ErrBodyTooLarge, status: http.StatusRequestEntityTooLarge},
	} {
		handler := api.NewNetworkHandler(failingIdentity{err: tc.err}, pairingmocks.NewPairing(t), generations(t), &recorder{}, zerolog.Nop())
		rec := httptest.NewRecorder()

		handler.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: "/v1/sessions"}, validSignature))

		assert.Equal(t, tc.status, rec.Code, tc.err)
	}
}

func TestTheSocketServesTheRoutesAndTheAdministrationMarkedLocal(t *testing.T) {
	routes := &recorder{}
	people := adminmocks.NewAdmin(t)
	people.EXPECT().ListUsers(mock.Anything).Return(nil, nil)
	handler := api.NewSocketHandler(routes, pairingmocks.NewPairing(t), people, zerolog.Nop())

	for _, route := range api.Routes() {
		if api.SocketOnly(route) {
			continue
		}
		routes.ctx = nil
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, routeRequest(t, route, ""))

		assert.Equal(t, http.StatusTeapot, rec.Code, route)
		require.NotNil(t, routes.ctx, route)
		assert.True(t, identity.IsLocal(routes.ctx), route)
	}
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: "/v1/admin/users"}, ""))
	assert.Equal(t, http.StatusOK, rec.Code)
	rec = httptest.NewRecorder()
	handler.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: "/v1/admin/nothing"}, ""))
	assert.Equal(t, http.StatusNotFound, rec.Code)
}

func TestTheSocketDoesNotServeThePairing(t *testing.T) {
	routes := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), streammocks.NewStream(t), searchmocks.NewSearchIndex(t),
		defaultUser, projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t),
		inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	handler := api.NewSocketHandler(routes, pairingmocks.NewPairing(t), adminmocks.NewAdmin(t), zerolog.Nop())
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodPost, Path: "/v1/pair"}, ""))

	assert.Equal(t, http.StatusNotFound, rec.Code)
	assert.Equal(t, "NOT_FOUND", errorCode(t, rec))
}

func TestEveryRouteIsServedOnOneListenerAtLeast(t *testing.T) {
	for _, route := range api.Routes() {
		assert.False(t, api.SocketOnly(route) && api.NetworkOnly(route), route)
	}
	assert.True(t, api.NetworkOnly(api.Route{Method: http.MethodPost, Path: "/v1/pair"}))
	assert.True(t, api.SocketOnly(api.Route{Method: http.MethodGet, Path: "/v1/admin/users"}))
	assert.False(t, api.SocketOnly(api.Route{Method: http.MethodGet, Path: "/v1/keys"}), "keys on both")
	assert.False(t, api.NetworkOnly(api.Route{Method: http.MethodGet, Path: "/v1/keys"}), "keys on both")
}

func TestTheStreamActsForTheUserOfTheListenerFromTheGenerationTakenFirst(t *testing.T) {
	events := streammocks.NewStream(t)
	var (
		got        string
		generation uint64
		taken      bool
	)
	events.EXPECT().Generation().Return(7).Once()
	events.EXPECT().ServeHTTP(mock.Anything, mock.Anything).Run(func(w http.ResponseWriter, r *http.Request) {
		got, _ = identity.UserFrom(r.Context())
		generation, taken = stream.GenerationFrom(r.Context())
		w.WriteHeader(http.StatusSwitchingProtocols)
	})
	routes := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), events, searchmocks.NewSearchIndex(t), identity.Resolved(),
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t),
		inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	handler := api.NewNetworkHandler(orderedIdentity{events: events}, pairingmocks.NewPairing(t), events, routes, zerolog.Nop())
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: "/v1/stream"}, validSignature))

	assert.Equal(t, http.StatusSwitchingProtocols, rec.Code)
	assert.Equal(t, person, got)
	assert.True(t, taken)
	assert.Equal(t, uint64(7), generation)
}

func TestModuleProvidesTheHandlerOfEachListener(t *testing.T) {
	var socket, network http.Handler
	machines := mocks.NewMachineService(t)
	machines.EXPECT().Get(mock.Anything).Return(studio, nil)
	supply := func(value, iface any) fx.Option { return fx.Supply(fx.Annotate(value, fx.As(iface))) }
	fxtest.New(t,
		fx.Supply(zerolog.Nop()),
		supply(machines, new(machine.MachineService)),
		supply(toolmocks.NewTools(t), new(tool.Tools)),
		supply(generations(t), new(stream.Stream)),
		supply(searchmocks.NewSearchIndex(t), new(search.SearchIndex)),
		supply(defaultUser, new(identity.Identity)),
		fx.Supply(fx.Annotate(signedIdentity{}, fx.As(new(identity.Identity)), fx.ResultTags(`name:"network"`))),
		supply(projectmocks.NewProjectRepository(t), new(project.ProjectRepository)),
		supply(projectmocks.NewFolderInspector(t), new(project.FolderInspector)),
		supply(sessionmocks.NewSessionService(t), new(sessionservice.SessionService)),
		supply(modulemocks.NewRunner(t), new(module.Runner)),
		supply(inspectormocks.NewInspector(t), new(inspector.Inspector)),
		supply(importermocks.NewService(t), new(importer.Service)),
		supply(directorymocks.NewDisk(t), new(directory.Disk)),
		supply(usermocks.NewKeyRepository(t), new(user.KeyRepository)),
		supply(cardmocks.NewRepository(t), new(card.Repository)),
		supply(taskmocks.NewTaskService(t), new(taskservice.TaskService)),
		supply(runmocks.NewTaskRunService(t), new(taskrunservice.TaskRunService)),
		supply(pairingmocks.NewPairing(t), new(pairing.Pairing)),
		supply(adminmocks.NewAdmin(t), new(admin.Admin)),
		api.Module,
		fx.Invoke(fx.Annotate(func(s, n http.Handler) { socket, network = s, n }, fx.ParamTags(`name:"socket"`, `name:"network"`))),
	).RequireStart().RequireStop()

	rec := httptest.NewRecorder()
	network.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: "/v1/machine"}, ""))
	requireUnauthenticated(t, rec, "the network")
	rec = httptest.NewRecorder()
	socket.ServeHTTP(rec, routeRequest(t, api.Route{Method: http.MethodGet, Path: "/v1/machine"}, ""))
	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Contains(t, rec.Body.String(), "studio")
}

// bodyIdentity acts for person when the body of the request is the one it expects, as the signed
// identity checks the digest of the body.
type bodyIdentity struct{ want []byte }

func (b bodyIdentity) UserID(r *http.Request) (string, error) {
	got, err := io.ReadAll(r.Body)
	if err != nil || !bytes.Equal(got, b.want) {
		return "", identity.ErrUnauthenticated
	}
	r.Body = io.NopCloser(bytes.NewReader(got))
	return person, nil
}

// echo answers the body it reads.
type echo struct{}

func (echo) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	_, _ = w.Write(body)
}

func TestTheNetworkReadsABodyAsLargeAsTheAPIAcceptsAndNoMore(t *testing.T) {
	const most = 24 << 20
	largest := bytes.Repeat([]byte{'x'}, most)
	handler := api.NewNetworkHandler(bodyIdentity{want: largest}, pairingmocks.NewPairing(t), generations(t), echo{}, zerolog.Nop())

	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", bytes.NewReader(largest)))
	assert.Equal(t, http.StatusOK, rec.Code)
	assert.Equal(t, most, rec.Body.Len(), "the route reads the body whole after the identity")

	for name, r := range map[string]*http.Request{
		"read":     httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", bytes.NewReader(append(largest, 'x'))),
		"declared": httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", bytes.NewReader(nil)),
	} {
		if name == "declared" {
			r.ContentLength = most + 1
		}
		rec := httptest.NewRecorder()
		api.NewNetworkHandler(signedIdentity{}, pairingmocks.NewPairing(t), generations(t), &recorder{}, zerolog.Nop()).ServeHTTP(rec, r)

		assert.Equal(t, http.StatusRequestEntityTooLarge, rec.Code, name)
		assert.Equal(t, "PAYLOAD_TOO_LARGE", errorCode(t, rec), name)
	}
}

// brokenBody fails every read, as a client that left.
type brokenBody struct{}

func (brokenBody) Read([]byte) (int, error) { return 0, errors.New("gone") }

func TestTheNetworkRefusesABodyItCannotRead(t *testing.T) {
	rec := httptest.NewRecorder()

	api.NewNetworkHandler(signedIdentity{}, pairingmocks.NewPairing(t), generations(t), &recorder{}, zerolog.Nop()).ServeHTTP(rec,
		httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/v1/sessions", brokenBody{}))

	assert.Equal(t, http.StatusBadRequest, rec.Code)
}

// send sends server the head of a request, line by line, that declares a body of size bytes, then
// body, and returns the connection and what the server answers on it.
func send(t *testing.T, server *httptest.Server, head []string, size int, body []byte) (net.Conn, *bufio.Reader) {
	t.Helper()
	conn, err := (&net.Dialer{}).DialContext(t.Context(), "tcp", server.Listener.Addr().String())
	require.NoError(t, err)
	t.Cleanup(func() { _ = conn.Close() })
	lines := append(append([]string{}, head...), "Host: hubloo")
	if size > 0 {
		lines = append(lines, "Content-Length: "+strconv.Itoa(size))
	}
	_, err = io.WriteString(conn, strings.Join(lines, "\r\n")+"\r\n\r\n")
	require.NoError(t, err)
	_, err = conn.Write(body)
	require.NoError(t, err)
	return conn, bufio.NewReader(conn)
}

// answer reads the answer of the server on conn. Its deadline only guards against a hang.
func answer(t *testing.T, conn net.Conn, answers *bufio.Reader) *http.Response {
	t.Helper()
	require.NoError(t, conn.SetReadDeadline(time.Now().Add(30*time.Second)))
	res, err := http.ReadResponse(answers, nil)
	require.NoError(t, err)
	t.Cleanup(func() { _ = res.Body.Close() })
	return res
}

// requireTimedOut fails unless res is the envelope of DEADLINE_EXCEEDED, whose connection the
// server closes right after.
func requireTimedOut(t *testing.T, res *http.Response, answers *bufio.Reader, what string) {
	t.Helper()
	require.Equal(t, http.StatusRequestTimeout, res.StatusCode, what)
	assert.True(t, res.Close, "%s: the answer closes the connection", what)
	body, err := io.ReadAll(res.Body)
	require.NoError(t, err, what)
	var envelope map[string]any
	require.NoError(t, json.Unmarshal(body, &envelope), what)
	assert.Equal(t, "DEADLINE_EXCEEDED", envelope["code"], what)
	_, err = answers.ReadByte()
	assert.ErrorIs(t, err, io.EOF, "%s: the server closed the connection", what)
}

func TestTheNetworkRefusesABodyThatStopsArriving(t *testing.T) {
	t.Cleanup(api.SetBodyDeadlines(300*time.Millisecond, time.Minute))
	for name, path := range map[string]string{"a route": "/v1/sessions", "the pairing": "/v1/pair"} {
		pairings := pairingmocks.NewPairing(t)
		pairings.EXPECT().Pending().Return(true).Maybe()
		server := httptest.NewServer(api.NewNetworkHandler(signedIdentity{}, pairings, generations(t), &recorder{}, zerolog.Nop()))
		t.Cleanup(server.Close)

		conn, answers := send(t, server, []string{"POST " + path + " HTTP/1.1"}, 1<<10, bytes.Repeat([]byte{'x'}, 10))

		requireTimedOut(t, answer(t, conn, answers), answers, name)
	}
}

func TestTheNetworkWaitsForABodyThatKeepsArriving(t *testing.T) {
	const idle = 400 * time.Millisecond
	t.Cleanup(api.SetBodyDeadlines(idle, time.Minute))
	// The route outlives the wait for the body: once read whole, nothing bounds the request.
	route := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		time.Sleep(2 * idle)
		if r.Context().Err() != nil {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		_, _ = w.Write(body)
	})
	server := httptest.NewServer(api.NewNetworkHandler(signedIdentity{}, pairingmocks.NewPairing(t), generations(t), route, zerolog.Nop()))
	t.Cleanup(server.Close)

	conn, answers := send(t, server, []string{"POST /v1/sessions HTTP/1.1", "Signature: " + validSignature}, 4, []byte("h"))
	for _, b := range []byte("ubl") {
		time.Sleep(idle / 2)
		_, err := conn.Write([]byte{b})
		require.NoError(t, err)
	}
	res := answer(t, conn, answers)

	require.Equal(t, http.StatusOK, res.StatusCode)
	got, err := io.ReadAll(res.Body)
	require.NoError(t, err)
	assert.Equal(t, "hubl", string(got))
}

func TestTheNetworkLetsTheRouteOfARequestWithoutABodyTakeItsTime(t *testing.T) {
	const idle = 200 * time.Millisecond
	t.Cleanup(api.SetBodyDeadlines(idle, time.Minute))
	route := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(2 * idle)
		if r.Context().Err() != nil {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusTeapot)
	})
	server := httptest.NewServer(api.NewNetworkHandler(signedIdentity{}, pairingmocks.NewPairing(t), generations(t), route, zerolog.Nop()))
	t.Cleanup(server.Close)

	conn, answers := send(t, server, []string{"GET /v1/machine HTTP/1.1", "Signature: " + validSignature}, 0, nil)

	assert.Equal(t, http.StatusTeapot, answer(t, conn, answers).StatusCode, "the request is not cancelled")
}

func TestTheNetworkRefusesABodyThatTakesTooLong(t *testing.T) {
	const idle, most = 400 * time.Millisecond, 1200 * time.Millisecond
	t.Cleanup(api.SetBodyDeadlines(idle, most))
	server := httptest.NewServer(api.NewNetworkHandler(signedIdentity{}, pairingmocks.NewPairing(t), generations(t), &recorder{}, zerolog.Nop()))
	t.Cleanup(server.Close)
	start := time.Now()
	conn, answers := send(t, server, []string{"POST /v1/sessions HTTP/1.1"}, 1<<10, []byte("x"))
	answered := make(chan struct{})
	trickled := make(chan struct{})
	go func() {
		defer close(trickled)
		for {
			select {
			case <-answered:
				return
			case <-time.After(idle / 2):
			}
			if _, err := conn.Write([]byte("x")); err != nil {
				return
			}
		}
	}()

	res := answer(t, conn, answers)
	close(answered)
	<-trickled

	requireTimedOut(t, res, answers, "still arriving")
	assert.GreaterOrEqual(t, time.Since(start), most, "refused for its length, not for a pause")
}

func TestTheNetworkKeepsAStreamOpenPastTheWaitForABody(t *testing.T) {
	const idle, most = 200 * time.Millisecond, 500 * time.Millisecond
	t.Cleanup(api.SetBodyDeadlines(idle, most))
	events := streammocks.NewStream(t)
	// The server no longer tracks a connection taken over, so the test waits for the stream to end,
	// once its connection closes, before the mock checks its calls and reads the request and the
	// writer the stream still holds. Cleanups run in reverse: this one runs before that check.
	started, done := make(chan struct{}), make(chan struct{})
	t.Cleanup(func() {
		select {
		case <-started:
			<-done
		default:
		}
	})
	events.EXPECT().Generation().Return(0)
	// The stream takes the connection over and echoes what comes on it.
	events.EXPECT().ServeHTTP(mock.Anything, mock.Anything).Run(func(w http.ResponseWriter, _ *http.Request) {
		close(started)
		defer close(done)
		conn, rw, err := http.NewResponseController(w).Hijack()
		if err != nil {
			return
		}
		defer func() { _ = conn.Close() }()
		if _, err := io.WriteString(conn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: echo\r\nConnection: Upgrade\r\n\r\n"); err != nil {
			return
		}
		_, _ = io.Copy(conn, rw)
	})
	routes := api.NewHandler(mocks.NewMachineService(t), toolmocks.NewTools(t), events, searchmocks.NewSearchIndex(t), identity.Resolved(),
		projectmocks.NewProjectRepository(t), projectmocks.NewFolderInspector(t), sessionmocks.NewSessionService(t), modulemocks.NewRunner(t),
		inspectormocks.NewInspector(t), importermocks.NewService(t), directorymocks.NewDisk(t), usermocks.NewKeyRepository(t), cardmocks.NewRepository(t), taskmocks.NewTaskService(t), runmocks.NewTaskRunService(t), zerolog.Nop())
	server := httptest.NewServer(api.NewNetworkHandler(signedIdentity{}, pairingmocks.NewPairing(t), events, routes, zerolog.Nop()))
	t.Cleanup(server.Close)

	conn, answers := send(t, server, []string{"GET /v1/stream HTTP/1.1", "Signature: " + validSignature}, 0, nil)
	res := answer(t, conn, answers)
	require.Equal(t, http.StatusSwitchingProtocols, res.StatusCode)
	time.Sleep(most + idle)
	_, err := io.WriteString(conn, "ping")
	require.NoError(t, err)
	echoed := make([]byte, 4)
	_, err = io.ReadFull(answers, echoed)

	require.NoError(t, err, "the stream is still open")
	assert.Equal(t, "ping", string(echoed))
}
