package adminctl

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"time"

	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/api"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Client reaches the administration of the service of this machine.
type Client interface {
	// CreatePairing makes a pairing code.
	CreatePairing(ctx context.Context, req *hubloov1.CreatePairingRequest) (*hubloov1.CreatePairingResponse, error)
	// GetPairing returns where a code stands.
	GetPairing(ctx context.Context, codeID string) (*hubloov1.Pairing, error)
	// CancelPairing cancels a pending code.
	CancelPairing(ctx context.Context, codeID string) error
	// ListUsers returns the people of the service with their keys.
	ListUsers(ctx context.Context) ([]*hubloov1.AdminUser, error)
	// RemoveUser removes a person.
	RemoveUser(ctx context.Context, userID string) error
	// Address names where the service is reached, for the messages.
	Address() string
}

// APIError is an answer of the service that is not a success: its status and its envelope.
type APIError struct {
	Status  int
	Code    string
	Message string
}

func (e *APIError) Error() string {
	return e.Message + " (" + e.Code + ")"
}

// requestTimeout bounds each request, so that a hung service cannot hang a command.
const requestTimeout = 30 * time.Second

type socketClient struct {
	socket string
	client *http.Client
}

// NewSocketClient returns the Client of the service listening on the Unix socket at path.
func NewSocketClient(path string) Client {
	return &socketClient{socket: path, client: &http.Client{Timeout: requestTimeout, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "unix", path)
		},
	}}}
}

func (c *socketClient) Address() string {
	return "unix:" + c.socket
}

func (c *socketClient) CreatePairing(ctx context.Context, req *hubloov1.CreatePairingRequest) (*hubloov1.CreatePairingResponse, error) {
	created := &hubloov1.CreatePairingResponse{}
	return created, c.call(ctx, http.MethodPost, "/v1/admin/pairings", req, created)
}

func (c *socketClient) GetPairing(ctx context.Context, codeID string) (*hubloov1.Pairing, error) {
	got := &hubloov1.GetPairingResponse{}
	if err := c.call(ctx, http.MethodGet, "/v1/admin/pairings/"+codeID, nil, got); err != nil {
		return nil, err
	}
	return got.GetPairing(), nil
}

func (c *socketClient) CancelPairing(ctx context.Context, codeID string) error {
	return c.call(ctx, http.MethodDelete, "/v1/admin/pairings/"+codeID, nil, &hubloov1.CancelPairingResponse{})
}

func (c *socketClient) ListUsers(ctx context.Context) ([]*hubloov1.AdminUser, error) {
	listed := &hubloov1.ListUsersResponse{}
	if err := c.call(ctx, http.MethodGet, "/v1/admin/users", nil, listed); err != nil {
		return nil, err
	}
	return listed.GetUsers(), nil
}

func (c *socketClient) RemoveUser(ctx context.Context, userID string) error {
	return c.call(ctx, http.MethodDelete, "/v1/admin/users/"+userID, nil, &hubloov1.RemoveUserResponse{})
}

// call sends req to the route in protobuf and reads the answer into resp, or returns the envelope
// of a failure as an *APIError.
func (c *socketClient) call(ctx context.Context, method, path string, req, resp proto.Message) error {
	var body io.Reader
	if req != nil {
		data, err := proto.Marshal(req)
		if err != nil {
			return fmt.Errorf("encode the request: %w", err)
		}
		body = bytes.NewReader(data)
	}
	// The host is ignored: the transport always dials the socket.
	r, err := http.NewRequestWithContext(ctx, method, "http://hubloo"+path, body)
	if err != nil {
		return fmt.Errorf("make the request: %w", err)
	}
	r.Header.Set("Content-Type", api.ContentTypeProtobuf)
	r.Header.Set("Accept", api.ContentTypeProtobuf)
	answer, err := c.client.Do(r)
	if err != nil {
		return fmt.Errorf("the service does not answer on %s: %w", c.Address(), err)
	}
	defer func() { _ = answer.Body.Close() }()
	data, err := io.ReadAll(answer.Body)
	if err != nil {
		return fmt.Errorf("read the answer of the service: %w", err)
	}
	if answer.StatusCode != http.StatusOK {
		envelope := &hubloov1.Error{}
		if err := proto.Unmarshal(data, envelope); err != nil || envelope.GetCode() == "" {
			return &APIError{Status: answer.StatusCode, Code: "UNKNOWN", Message: answer.Status}
		}
		return &APIError{Status: answer.StatusCode, Code: envelope.GetCode(), Message: envelope.GetMessage()}
	}
	if err := proto.Unmarshal(data, resp); err != nil {
		return fmt.Errorf("read the answer of the service: %w", err)
	}
	return nil
}
