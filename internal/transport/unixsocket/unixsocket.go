// Package unixsocket is the transport of a local machine: a Unix socket only its owner can open.
package unixsocket

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/datadir"
	"github.com/hubloo/hubloo/internal/transport"
)

// probeTimeout bounds the dial that checks whether a socket left behind still answers.
const probeTimeout = time.Second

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

// Peer answers the same for every request: whoever connects is a process of the owner of the
// service, which the listener checked.
func (s *socket) Peer(*http.Request) transport.Peer {
	return transport.Peer{Address: "local"}
}

// Listen creates the directory of the socket for its owner only, replaces a socket left by a
// previous run and opens the socket for its owner only. The listener only hands out the
// connections of processes of the same user.
func (s *socket) Listen(ctx context.Context) (net.Listener, error) {
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return nil, fmt.Errorf("create the directory of the socket: %w", err)
	}
	if err := removeStale(ctx, s.path); err != nil {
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
	return &listener{Listener: ln, uid: os.Getuid(), peer: peerUID}, nil
}

// removeStale removes the socket a previous run left behind, and refuses to remove anything else
// or a socket that still answers. The lock of the data directory keeps out another service of this
// build; the dial also keeps out one that holds no lock, such as an older build.
func removeStale(ctx context.Context, path string) error {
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
	probeCtx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	if conn, err := (&net.Dialer{}).DialContext(probeCtx, "unix", path); err == nil {
		_ = conn.Close()
		return fmt.Errorf("another hubloo service answers on %s: %w", path, datadir.ErrServiceRunning)
	}
	if err := os.Remove(path); err != nil {
		return fmt.Errorf("remove the previous socket: %w", err)
	}
	return nil
}

// listener hands out only the connections of the user uid, whose peer it reads with peer.
type listener struct {
	net.Listener
	uid  int
	peer func(net.Conn) (int, error)
}

// Accept returns the next connection of the user and closes those of anyone else, or whose peer
// cannot be read. The mode of the socket already keeps others out; the check holds even when that
// mode is loosened.
func (l *listener) Accept() (net.Conn, error) {
	for {
		conn, err := l.Listener.Accept()
		if err != nil {
			return nil, err //nolint:wrapcheck // http.Server inspects the error of the listener
		}
		if uid, err := l.peer(conn); err == nil && uid == l.uid {
			return conn, nil
		}
		_ = conn.Close()
	}
}
