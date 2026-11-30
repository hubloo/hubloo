// Package unixsocket is the transport of a local machine: a Unix socket only its owner can open.
package unixsocket

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"os"
	"path/filepath"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/transport"
)

// Module provides the Unix socket of the configuration as the Transport.
var Module = fx.Module("unixsocket", fx.Provide(
	fx.Annotate(func(cfg config.Config) transport.Transport { return New(cfg.SocketPath()) },
		fx.As(new(transport.Transport))),
))

type socket struct {
	path string
}

// New returns the transport listening on the Unix socket at path.
func New(path string) transport.Transport {
	return &socket{path: path}
}

func (s *socket) Address() string {
	return "unix:" + s.path
}

// Listen creates the directory of the socket for its owner only, replaces a socket left by a
// previous run and opens the socket for its owner only.
func (s *socket) Listen(ctx context.Context) (net.Listener, error) {
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return nil, fmt.Errorf("create the directory of the socket: %w", err)
	}
	if err := removeStale(s.path); err != nil {
		return nil, err
	}
	ln, err := (&net.ListenConfig{}).Listen(ctx, "unix", s.path)
	if err != nil {
		return nil, fmt.Errorf("open the socket: %w", err)
	}
	if err := os.Chmod(s.path, 0o600); err != nil {
		_ = ln.Close()
		return nil, fmt.Errorf("restrict the socket to its owner: %w", err)
	}
	return ln, nil
}

// removeStale removes the socket a previous run left behind, and refuses to remove anything else.
func removeStale(path string) error {
	info, err := os.Lstat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("inspect the socket path: %w", err)
	}
	if info.Mode()&fs.ModeSocket == 0 {
		return fmt.Errorf("%s exists and is not a socket", path)
	}
	if err := os.Remove(path); err != nil {
		return fmt.Errorf("remove the previous socket: %w", err)
	}
	return nil
}
