// Package machine knows the identity of the machine whose service runs: its identifier, kept in
// the data directory so it survives restarts, its name, its platform and the public keys of its
// service, which prove it.
package machine

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/serverkey"
	"github.com/hubloo/hubloo/pkg/kit/id"
	"github.com/hubloo/hubloo/pkg/kit/system"
	"github.com/hubloo/hubloo/pkg/version"
)

// Module provides the MachineService.
var Module = fx.Module("machine", fx.Provide(NewMachineService))

// APIVersions are the versions of the API this build serves.
var APIVersions = []string{"v1"}

// ErrInvalidChallenge is returned when a challenge to prove the service is not
// serverkey.HelloChallengeSize bytes.
var ErrInvalidChallenge = errors.New("INVALID_CHALLENGE")

// MachineService answers the identity of this machine.
type MachineService interface {
	// Get returns the machine, with the public keys of its service.
	Get(ctx context.Context) (*hubloov1.Machine, error)
	// Prove returns the proof of the service for the challenge of a client, as Hello.server_proof
	// carries it: the signature (r‖s) by the signing key of the service over
	// serverkey.HelloDigest of the challenge and the identifier of the machine (docs/remote.md). A
	// challenge that is not serverkey.HelloChallengeSize bytes fails with ErrInvalidChallenge.
	Prove(ctx context.Context, challenge []byte) ([]byte, error)
}

// Hostname returns the name of the machine; SystemName outside the tests.
type Hostname func() (string, error)

type machineService struct {
	idPath   string
	hostname Hostname
	keys     serverkey.ServerKey

	// mu guards machineID, the identifier once read or created: concurrent first calls must agree
	// on one identifier.
	mu        sync.Mutex
	machineID string
}

// NewMachineService returns the service of the machine whose identity lives in the data directory,
// whose name sys reads and whose service keys keeps.
func NewMachineService(cfg config.Config, sys system.System, keys serverkey.ServerKey) MachineService {
	return NewMachineServiceWithHostname(cfg, SystemName(sys), keys)
}

// NewMachineServiceWithHostname is NewMachineService with the name of the machine read from
// hostname.
func NewMachineServiceWithHostname(cfg config.Config, hostname Hostname, keys serverkey.ServerKey) MachineService {
	return &machineService{idPath: filepath.Join(cfg.DataDir, "machine-id"), hostname: hostname, keys: keys}
}

func (s *machineService) Get(ctx context.Context) (*hubloov1.Machine, error) {
	machineID, err := s.identifier()
	if err != nil {
		return nil, err
	}
	name, err := s.hostname()
	if err != nil {
		return nil, fmt.Errorf("read the name of the machine: %w", err)
	}
	keys, err := s.keys.Keys(ctx)
	if err != nil {
		return nil, fmt.Errorf("read the keys of the service: %w", err)
	}
	return &hubloov1.Machine{
		Id:          machineID,
		Name:        strings.TrimSuffix(name, ".local"),
		Os:          runtime.GOOS,
		Arch:        runtime.GOARCH,
		Version:     version.Version,
		ApiVersions: APIVersions,
		Keys:        keys,
	}, nil
}

func (s *machineService) Prove(ctx context.Context, challenge []byte) ([]byte, error) {
	if len(challenge) != serverkey.HelloChallengeSize {
		return nil, fmt.Errorf("a challenge of %d bytes: %w", len(challenge), ErrInvalidChallenge)
	}
	machineID, err := s.identifier()
	if err != nil {
		return nil, err
	}
	proof, err := s.keys.Sign(ctx, serverkey.HelloDigest(challenge, machineID))
	if err != nil {
		return nil, fmt.Errorf("sign the proof of the hello: %w", err)
	}
	return proof, nil
}

// identifier returns the identifier of the machine, read or created by the first call that
// succeeds and kept for the life of the service.
func (s *machineService) identifier() (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.machineID != "" {
		return s.machineID, nil
	}
	machineID, err := s.loadOrCreate()
	if err != nil {
		return "", err
	}
	s.machineID = machineID
	return machineID, nil
}

func (s *machineService) loadOrCreate() (string, error) {
	machineID, err := s.load()
	if !errors.Is(err, fs.ErrNotExist) {
		return machineID, err
	}
	if err := s.create(); err != nil {
		return "", err
	}
	// Whoever created the file first, this process or another, decided the identifier.
	return s.load()
}

func (s *machineService) load() (string, error) {
	data, err := os.ReadFile(s.idPath)
	if errors.Is(err, fs.ErrNotExist) {
		return "", err //nolint:wrapcheck // loadOrCreate checks it
	}
	if err != nil {
		return "", fmt.Errorf("read the identifier of the machine: %w", err)
	}
	existing := strings.TrimSpace(string(data))
	if !id.HasPrefix(existing, "mch") {
		return "", fmt.Errorf("%s holds no machine identifier", s.idPath)
	}
	return existing, nil
}

// create writes a new identifier to a temporary file, then links it to its path: the link appears
// complete or not at all, and fails when another process linked its own first, which then wins.
func (s *machineService) create() error {
	created, err := id.New("mch")
	if err != nil {
		return err //nolint:wrapcheck // already says what failed
	}
	dir := filepath.Dir(s.idPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create the data directory: %w", err)
	}
	tmp, err := os.CreateTemp(dir, ".machine-id-*")
	if err != nil {
		return fmt.Errorf("write the identifier of the machine: %w", err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	_, err = tmp.WriteString(created + "\n")
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return fmt.Errorf("write the identifier of the machine: %w", err)
	}
	if err := os.Link(tmp.Name(), s.idPath); err != nil && !errors.Is(err, fs.ErrExist) {
		return fmt.Errorf("write the identifier of the machine: %w", err)
	}
	return nil
}
