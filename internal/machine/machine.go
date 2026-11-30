// Package machine knows the identity of the machine whose service runs: its identifier, kept in
// the data directory so it survives restarts, its name and its platform.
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
	"github.com/hubloo/hubloo/pkg/kit/id"
	"github.com/hubloo/hubloo/pkg/kit/system"
	"github.com/hubloo/hubloo/pkg/version"
)

// Module provides the MachineService.
var Module = fx.Module("machine", fx.Provide(NewMachineService))

// APIVersions are the versions of the API this build serves.
var APIVersions = []string{"v1"}

// MachineService answers the identity of this machine.
type MachineService interface {
	// Get returns the machine.
	Get(ctx context.Context) (*hubloov1.Machine, error)
}

// Hostname returns the name of the machine; SystemName outside the tests.
type Hostname func() (string, error)

type machineService struct {
	idPath   string
	hostname Hostname

	// mu guards machineID, the identifier once read or created: concurrent first calls must agree
	// on one identifier.
	mu        sync.Mutex
	machineID string
}

// NewMachineService returns the service of the machine whose identity lives in the data directory
// and whose name sys reads.
func NewMachineService(cfg config.Config, sys system.System) MachineService {
	return &machineService{idPath: filepath.Join(cfg.DataDir, "machine-id"), hostname: SystemName(sys)}
}

// NewMachineServiceWithHostname is NewMachineService with the name of the machine read from
// hostname.
func NewMachineServiceWithHostname(cfg config.Config, hostname Hostname) MachineService {
	return &machineService{idPath: filepath.Join(cfg.DataDir, "machine-id"), hostname: hostname}
}

func (s *machineService) Get(context.Context) (*hubloov1.Machine, error) {
	machineID, err := s.identifier()
	if err != nil {
		return nil, err
	}
	name, err := s.hostname()
	if err != nil {
		return nil, fmt.Errorf("read the name of the machine: %w", err)
	}
	return &hubloov1.Machine{
		Id:          machineID,
		Name:        strings.TrimSuffix(name, ".local"),
		Os:          runtime.GOOS,
		Arch:        runtime.GOARCH,
		Version:     version.Version,
		ApiVersions: APIVersions,
	}, nil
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
