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

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/id"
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

// Hostname returns the name of the machine; os.Hostname outside the tests.
type Hostname func() (string, error)

type machineService struct {
	idPath   string
	hostname Hostname
}

// NewMachineService returns the service of the machine whose identity lives in the data directory.
func NewMachineService(cfg config.Config) MachineService {
	return &machineService{idPath: filepath.Join(cfg.DataDir, "machine-id"), hostname: os.Hostname}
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

// identifier returns the identifier of the machine, created on the first call.
func (s *machineService) identifier() (string, error) {
	data, err := os.ReadFile(s.idPath)
	if err == nil {
		existing := strings.TrimSpace(string(data))
		if !id.HasPrefix(existing, "mch") {
			return "", fmt.Errorf("%s holds no machine identifier", s.idPath)
		}
		return existing, nil
	}
	if !errors.Is(err, fs.ErrNotExist) {
		return "", fmt.Errorf("read the identifier of the machine: %w", err)
	}
	created, err := id.New("mch")
	if err != nil {
		return "", err //nolint:wrapcheck // already says what failed
	}
	if err := os.MkdirAll(filepath.Dir(s.idPath), 0o700); err != nil {
		return "", fmt.Errorf("create the data directory: %w", err)
	}
	if err := os.WriteFile(s.idPath, []byte(created+"\n"), 0o600); err != nil {
		return "", fmt.Errorf("write the identifier of the machine: %w", err)
	}
	return created, nil
}
