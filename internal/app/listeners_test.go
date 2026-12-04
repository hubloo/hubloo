package app_test

import (
	"bufio"
	"bytes"
	"context"
	"crypto/tls"
	"io"
	"net"
	"net/http"
	"net/http/httptrace"
	"strconv"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/app"
	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity/signed/signedtest"
	"github.com/hubloo/hubloo/internal/pairing"
)

// freePort returns a port of the loopback nobody listens on.
func freePort(t *testing.T) string {
	t.Helper()
	ln, err := (&net.ListenConfig{}).Listen(t.Context(), "tcp", "127.0.0.1:0")
	require.NoError(t, err)
	_, port, err := net.SplitHostPort(ln.Addr().String())
	require.NoError(t, err)
	require.NoError(t, ln.Close())
	return port
}

// running starts the service on cfg, with all its real modules, and stops it at the end of the
// test.
func running(t *testing.T, cfg config.Config) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	go func() { done <- app.Run(ctx, cfg, zerolog.Nop()) }()
	t.Cleanup(func() {
		cancel()
		require.NoError(t, <-done)
	})
	require.Eventually(t, func() bool { return get(t, cfg.SocketPath(), "/v1/health") == http.StatusOK }, 15*time.Second, 20*time.Millisecond)
}

// call sends req to url through client in protobuf, signed by signer when there is one, and reads
// the answer into resp when it is a success; it returns the status.
func call(t *testing.T, client *http.Client, signer *signedtest.Signer, method, url string, req, resp proto.Message) int {
	t.Helper()
	var body []byte
	if req != nil {
		var err error
		body, err = proto.Marshal(req)
		require.NoError(t, err)
	}
	r, err := http.NewRequestWithContext(t.Context(), method, url, bytes.NewReader(body))
	require.NoError(t, err)
	r.Header.Set("Content-Type", api.ContentTypeProtobuf)
	r.Header.Set("Accept", api.ContentTypeProtobuf)
	if signer != nil {
		signer.Sign(t, r)
	}
	got, err := client.Do(r)
	require.NoError(t, err)
	defer func() { _ = got.Body.Close() }()
	data, err := io.ReadAll(got.Body)
	require.NoError(t, err)
	if got.StatusCode == http.StatusOK && resp != nil {
		require.NoError(t, proto.Unmarshal(data, resp))
	}
	if got.StatusCode != http.StatusOK {
		var envelope hubloov1.Error
		require.NoError(t, proto.Unmarshal(data, &envelope), "%s", data)
	}
	return got.StatusCode
}

func socketClient(cfg config.Config) *http.Client {
	return &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", cfg.SocketPath())
		},
	}}
}

// machineOf reads the machine of the service over its socket.
func machineOf(t *testing.T, cfg config.Config) *hubloov1.Machine {
	t.Helper()
	got := &hubloov1.GetMachineResponse{}
	require.Equal(t, http.StatusOK, call(t, socketClient(cfg), nil, http.MethodGet, "http://hubloo/v1/machine", nil, got))
	return got.GetMachine()
}

// createPairing makes a code over the socket for req.
func createPairing(t *testing.T, cfg config.Config, req *hubloov1.CreatePairingRequest) *hubloov1.CreatePairingResponse {
	t.Helper()
	created := &hubloov1.CreatePairingResponse{}
	require.Equal(t, http.StatusOK, call(t, socketClient(cfg), nil, http.MethodPost, "http://hubloo/v1/admin/pairings", req, created))
	return created
}

// pairRequest is what the app of signer sends to pair with the code of created.
func pairRequest(t *testing.T, created *hubloov1.CreatePairingResponse, signer *signedtest.Signer) *hubloov1.PairRequest {
	t.Helper()
	code, err := pairing.DecodeCode(created.GetCode())
	require.NoError(t, err)
	return &hubloov1.PairRequest{
		CodeId: code.GetCodeId(), PublicKey: signer.PublicKey(t), DeviceName: "MacBook",
		Proof: pairing.Proof(code.GetSecret(), code.GetCodeId(), code.GetServerKeyId(), signer.KeyID(t)),
	}
}

func TestRunServesNoNetworkWhileItIsOff(t *testing.T) {
	port := freePort(t)
	cfg := config.Config{DataDir: dataDir(t), Network: config.NetworkOff, NetworkAddress: "127.0.0.1:" + port}
	running(t, cfg)

	_, err := (&net.Dialer{}).DialContext(t.Context(), "tcp", "127.0.0.1:"+port)
	require.Error(t, err)
	status := call(t, socketClient(cfg), nil, http.MethodPost, "http://hubloo/v1/admin/pairings",
		&hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: "antoine"}}, nil)
	assert.Equal(t, http.StatusConflict, status, "no code without a network")
}

func TestRunRefusesANetworkItDoesNotKnow(t *testing.T) {
	err := app.Run(t.Context(), config.Config{DataDir: dataDir(t), Network: "tailscale"}, zerolog.Nop())

	require.ErrorIs(t, err, config.ErrInvalid)
}

func TestRunPairsAndRemovesAPersonBehindCloudflare(t *testing.T) {
	port := freePort(t)
	cfg := config.Config{
		DataDir: dataDir(t), Network: config.NetworkCloudflare, NetworkAddress: ":" + port,
		PublicURL: "https://hubloo.example.com",
	}
	running(t, cfg)
	socket, network := socketClient(cfg), &http.Client{Timeout: 10 * time.Second}
	base := "http://127.0.0.1:" + port
	signer := signedtest.NewSigner(t, machineOf(t, cfg).GetId())
	newAntoine := &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: "antoine"}}

	assert.Equal(t, http.StatusUnauthorized, call(t, network, nil, http.MethodGet, base+"/v1/health", nil, nil))
	assert.Equal(t, http.StatusUnauthorized, call(t, network, nil, http.MethodPost, base+"/v1/pair", &hubloov1.PairRequest{}, nil),
		"no code pending")
	assert.Equal(t, http.StatusUnauthorized, call(t, network, signer, http.MethodGet, base+"/v1/sessions", nil, nil),
		"a key nobody paired")
	created := createPairing(t, cfg, newAntoine)

	paired := &hubloov1.PairResponse{}
	require.Equal(t, http.StatusOK, call(t, network, nil, http.MethodPost, base+"/v1/pair", pairRequest(t, created, signer), paired))

	assert.Equal(t, "antoine", paired.GetUser().GetName())
	assert.NotEmpty(t, paired.GetMachine().GetKeys().GetSigningPublicKey(), "the machine with its keys")
	state := &hubloov1.GetPairingResponse{}
	require.Equal(t, http.StatusOK, call(t, socket, nil, http.MethodGet,
		"http://hubloo/v1/admin/pairings/"+created.GetPairing().GetCodeId(), nil, state))
	assert.Equal(t, hubloov1.PairingState_PAIRING_STATE_USED, state.GetPairing().GetState())
	people := &hubloov1.ListUsersResponse{}
	require.Equal(t, http.StatusOK, call(t, socket, nil, http.MethodGet, "http://hubloo/v1/admin/users", nil, people))
	require.Len(t, people.GetUsers(), 2)
	assert.Equal(t, signer.KeyID(t), people.GetUsers()[1].GetKeys()[0].GetKeyId())
	assert.Equal(t, http.StatusOK, call(t, network, signer, http.MethodGet, base+"/v1/sessions", nil, nil),
		"the person reaches their sessions")
	assert.Equal(t, http.StatusUnauthorized, call(t, network, nil, http.MethodGet, base+"/v1/sessions", nil, nil),
		"unsigned, still refused")
	assert.Equal(t, http.StatusNotFound, call(t, network, signer, http.MethodGet, base+"/v1/admin/users", nil, nil),
		"the administration is not on the network")

	require.Equal(t, http.StatusOK, call(t, socket, nil, http.MethodDelete,
		"http://hubloo/v1/admin/users/"+paired.GetUser().GetId(), nil, nil))

	require.Equal(t, http.StatusOK, call(t, socket, nil, http.MethodGet, "http://hubloo/v1/admin/users", nil, people))
	assert.Len(t, people.GetUsers(), 1)
	assert.Equal(t, http.StatusUnauthorized, call(t, network, signer, http.MethodGet, base+"/v1/sessions", nil, nil),
		"their key is gone")
	assert.Equal(t, http.StatusConflict, call(t, socket, nil, http.MethodDelete,
		"http://hubloo/v1/admin/users/"+people.GetUsers()[0].GetUser().GetId(), nil, nil), "never the default user")
	again := createPairing(t, cfg, newAntoine)
	require.Equal(t, http.StatusOK, call(t, network, nil, http.MethodPost, base+"/v1/pair", pairRequest(t, again, signer), paired),
		"the same key and the same name pair again")
}

func TestRunPairsAPersonItNamesAfterTheirApp(t *testing.T) {
	port := freePort(t)
	cfg := config.Config{
		DataDir: dataDir(t), Network: config.NetworkCloudflare, NetworkAddress: ":" + port,
		PublicURL: "https://hubloo.example.com",
	}
	running(t, cfg)
	network := &http.Client{Timeout: 10 * time.Second}
	base := "http://127.0.0.1:" + port
	machine := machineOf(t, cfg).GetId()
	maxime, other := signedtest.NewSigner(t, machine), signedtest.NewSigner(t, machine)
	pairAs := func(signer *signedtest.Signer, displayName string) *hubloov1.PairResponse {
		t.Helper()
		created := createPairing(t, cfg, &hubloov1.CreatePairingRequest{})
		assert.Empty(t, created.GetPairing().GetUser().GetName(), "named as they pair")
		req := pairRequest(t, created, signer)
		req.DisplayName = displayName
		paired := &hubloov1.PairResponse{}
		require.Equal(t, http.StatusOK, call(t, network, nil, http.MethodPost, base+"/v1/pair", req, paired))
		return paired
	}

	first := pairAs(maxime, "Maxime")
	again := pairAs(maxime, "Someone Else")
	second := pairAs(other, "Maxime")

	assert.Equal(t, "maxime", first.GetUser().GetName())
	assert.Equal(t, first.GetUser().GetId(), again.GetUser().GetId(), "the key pairs its person again")
	assert.Equal(t, "maxime-2", second.GetUser().GetName())
	people := &hubloov1.ListUsersResponse{}
	require.Equal(t, http.StatusOK, call(t, socketClient(cfg), nil, http.MethodGet, "http://hubloo/v1/admin/users", nil, people))
	assert.Len(t, people.GetUsers(), 3, "the default user, maxime and maxime-2")
	assert.Equal(t, http.StatusOK, call(t, network, maxime, http.MethodGet, base+"/v1/sessions", nil, nil))
}

// tlsClient is a client of the service in mutual TLS that pins the signing key of machine,
// presenting cert when there is one.
func tlsClient(t *testing.T, machine *hubloov1.Machine, cert *tls.Certificate) *http.Client {
	t.Helper()
	pinned := machine.GetKeys().GetSigningPublicKey()
	require.NotEmpty(t, pinned)
	conf := &tls.Config{
		InsecureSkipVerify: true, //nolint:gosec // the key of the service is pinned below
		VerifyConnection: func(cs tls.ConnectionState) error {
			if !bytes.Equal(cs.PeerCertificates[0].RawSubjectPublicKeyInfo, pinned) {
				return tls.AlertError(42)
			}
			return nil
		},
	}
	if cert != nil {
		conf.Certificates = []tls.Certificate{*cert}
	}
	return &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{TLSClientConfig: conf, DisableKeepAlives: true}}
}

func TestRunPairsAPersonInMutualTLS(t *testing.T) {
	port := freePort(t)
	cfg := config.Config{
		DataDir: dataDir(t), Network: config.NetworkMTLS, NetworkAddress: "127.0.0.1:" + port,
		PublicURL: "https://127.0.0.1:" + port,
	}
	running(t, cfg)
	machine := machineOf(t, cfg)
	base := "https://127.0.0.1:" + port
	signer := signedtest.NewSigner(t, machine.GetId())
	cert := signer.Certificate(t)
	health, err := http.NewRequestWithContext(t.Context(), http.MethodGet, base+"/v1/health", nil)
	require.NoError(t, err)
	_, err = tlsClient(t, machine, &cert).Do(health) //nolint:bodyclose // it fails
	require.Error(t, err, "an unknown key is refused at the handshake")
	created := createPairing(t, cfg,
		&hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_ExistingUserName{ExistingUserName: "default"}})
	code, err := pairing.DecodeCode(created.GetCode())
	require.NoError(t, err)
	assert.Equal(t, hubloov1.NetworkMode_NETWORK_MODE_MTLS, code.GetMode())

	assert.Equal(t, http.StatusUnauthorized, call(t, tlsClient(t, machine, nil), nil, http.MethodPost, base+"/v1/pair",
		pairRequest(t, created, signer), nil), "without the certificate of the key paired")
	paired := &hubloov1.PairResponse{}
	require.Equal(t, http.StatusOK, call(t, tlsClient(t, machine, &cert), nil, http.MethodPost, base+"/v1/pair",
		pairRequest(t, created, signer), paired))

	assert.Equal(t, "default", paired.GetUser().GetName())
	assert.Equal(t, http.StatusOK, call(t, tlsClient(t, machine, &cert), signer, http.MethodGet, base+"/v1/sessions", nil, nil),
		"the owner reaches their sessions from another device")
	assert.Equal(t, http.StatusUnauthorized, call(t, tlsClient(t, machine, &cert), nil, http.MethodGet, base+"/v1/health", nil, nil),
		"let in at the handshake, still unsigned")
	stranger := signedtest.NewSigner(t, machine.GetId()).Certificate(t)
	_, err = tlsClient(t, machine, &stranger).Do(health) //nolint:bodyclose // it fails
	require.Error(t, err, "once no code is pending, an unknown key is refused at the handshake again")
}

// keptAlive is a client of the service in mutual TLS that keeps one connection alive, pinning the
// signing key of machine and presenting cert when there is one.
func keptAlive(t *testing.T, machine *hubloov1.Machine, cert *tls.Certificate) *http.Client {
	t.Helper()
	client := tlsClient(t, machine, cert)
	transport, ok := client.Transport.(*http.Transport)
	require.True(t, ok)
	transport.DisableKeepAlives = false
	transport.MaxConnsPerHost = 1
	return client
}

// signedGet sends a GET of url through client, signed by signer, and returns its status and
// whether it went over a connection the client had already.
func signedGet(t *testing.T, client *http.Client, signer *signedtest.Signer, url string) (int, bool) {
	t.Helper()
	var reused bool
	ctx := httptrace.WithClientTrace(t.Context(), &httptrace.ClientTrace{
		GotConn: func(info httptrace.GotConnInfo) { reused = info.Reused },
	})
	r, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	require.NoError(t, err)
	signer.Sign(t, r)
	resp, err := client.Do(r)
	require.NoError(t, err)
	_, _ = io.Copy(io.Discard, resp.Body)
	require.NoError(t, resp.Body.Close())
	return resp.StatusCode, reused
}

// A connection let in at the handshake only because a code was pending reaches no signed route,
// neither while the code is pending nor once it is used, though it stays open.
func TestRunRefusesTheSignedRoutesToAConnectionLetInByAPendingCode(t *testing.T) {
	port := freePort(t)
	cfg := config.Config{
		DataDir: dataDir(t), Network: config.NetworkMTLS, NetworkAddress: "127.0.0.1:" + port,
		PublicURL: "https://127.0.0.1:" + port,
	}
	running(t, cfg)
	machine := machineOf(t, cfg)
	sessions := "https://127.0.0.1:" + port + "/v1/sessions"
	owner, stranger := signedtest.NewSigner(t, machine.GetId()), signedtest.NewSigner(t, machine.GetId())
	ownerCert, strangerCert := owner.Certificate(t), stranger.Certificate(t)
	created := createPairing(t, cfg,
		&hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_ExistingUserName{ExistingUserName: "default"}})
	bare, strange := keptAlive(t, machine, nil), keptAlive(t, machine, &strangerCert)

	status, _ := signedGet(t, bare, owner, sessions)
	assert.Equal(t, http.StatusUnauthorized, status, "no certificate, the code pending")
	status, _ = signedGet(t, strange, stranger, sessions)
	assert.Equal(t, http.StatusUnauthorized, status, "an unknown key, the code pending")
	require.Equal(t, http.StatusOK, call(t, tlsClient(t, machine, &ownerCert), nil, http.MethodPost,
		"https://127.0.0.1:"+port+"/v1/pair", pairRequest(t, created, owner), nil))

	for name, tc := range map[string]struct {
		client *http.Client
		signer *signedtest.Signer
	}{
		"no certificate, signed by the key paired": {bare, owner},
		"an unknown key, signed by it":             {strange, stranger},
		"an unknown key, signed by the key paired": {strange, owner},
	} {
		status, reused := signedGet(t, tc.client, tc.signer, sessions)

		assert.Equal(t, http.StatusUnauthorized, status, name)
		assert.True(t, reused, "%s: over the connection let in by the code", name)
	}
	status, _ = signedGet(t, tlsClient(t, machine, &ownerCert), owner, sessions)
	assert.Equal(t, http.StatusOK, status, "the key paired, over its own certificate")
}

// rawPair sends the head of a POST /v1/pair with head, then body, over a new connection to
// address, and returns the status of the answer, read within a few seconds.
func rawPair(t *testing.T, address, head string, body []byte) int {
	t.Helper()
	conn, err := (&net.Dialer{}).DialContext(t.Context(), "tcp", address)
	require.NoError(t, err)
	defer func() { _ = conn.Close() }()
	require.NoError(t, conn.SetDeadline(time.Now().Add(10*time.Second)))
	_, err = io.WriteString(conn, "POST /v1/pair HTTP/1.1\r\nHost: hubloo\r\n"+head+"\r\n")
	require.NoError(t, err)
	// The service may answer and close before it took the whole body.
	go func() { _, _ = conn.Write(body) }()
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	require.NoError(t, err)
	_ = resp.Body.Close()
	return resp.StatusCode
}

// The pairing answers a large body at once, without waiting for it, or reading it, whole.
func TestRunRefusesALargePairingWithoutTakingItsBody(t *testing.T) {
	port := freePort(t)
	cfg := config.Config{
		DataDir: dataDir(t), Network: config.NetworkCloudflare, NetworkAddress: ":" + port,
		PublicURL: "https://hubloo.example.com",
	}
	running(t, cfg)
	createPairing(t, cfg, &hubloov1.CreatePairingRequest{Target: &hubloov1.CreatePairingRequest_NewUserName{NewUserName: "antoine"}})
	address := "127.0.0.1:" + port

	declared := rawPair(t, address, "Content-Length: 20971520\r\n", nil)
	chunk := bytes.Repeat([]byte{'x'}, 1<<20)
	chunked := rawPair(t, address, "Transfer-Encoding: chunked\r\n",
		append([]byte(strconv.FormatInt(int64(len(chunk)), 16)+"\r\n"), chunk...))

	assert.Equal(t, http.StatusRequestEntityTooLarge, declared, "a body declared too large, never sent")
	assert.Equal(t, http.StatusRequestEntityTooLarge, chunked, "a body sent past the cap")
}
