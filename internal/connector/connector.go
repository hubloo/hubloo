// Package connector describes the outside services a session works with (GitHub today, GitLab or
// Linear later): how a user authenticates to them, and the capabilities each offers, such as the
// pull requests of a branch or the checks of a commit. It knows no technology: the connectors live
// in sub-packages named after their service.
package connector

import (
	"errors"
	"time"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
)

// Module provides the Registry of the connectors provided in the Group, or of none when the
// configuration turns them off, and the Poller watching them.
var Module = fx.Module("connector",
	fx.Provide(
		fx.Annotate(newConfiguredRegistry, fx.ParamTags(``, Group)),
		NewPoller,
	),
	fx.Invoke(stopPoller),
)

// newConfiguredRegistry returns the registry of connectors, empty when the configuration turns
// them off: every repository then has no connector, and nothing reaches an outside service.
func newConfiguredRegistry(cfg config.Config, connectors ...Connector) Registry {
	if cfg.NoConnectors {
		return NewRegistry()
	}
	return NewRegistry(connectors...)
}

// Group is the Fx value group a connector is provided in, for the Registry to find it.
const Group = `group:"connectors"`

// The errors a connector answers.
var (
	// ErrUnauthorized is a credential the service refuses: missing, revoked or expired.
	ErrUnauthorized = errors.New("UNAUTHORIZED")
	// ErrForbidden is a credential that may not read what was asked.
	ErrForbidden = errors.New("FORBIDDEN")
	// ErrRateLimited is a service refusing more requests for now; see RateLimitError.
	ErrRateLimited = errors.New("RATE_LIMITED")
	// ErrUnavailable is a service that could not be reached or answered something unexpected.
	ErrUnavailable = errors.New("UNAVAILABLE")
	// ErrNoConnector is a repository no connector serves.
	ErrNoConnector = errors.New("NO_CONNECTOR")
	// ErrUnsupported is a connector lacking the capability asked for.
	ErrUnsupported = errors.New("UNSUPPORTED")
	// ErrInvalidRepo is a remote that names no repository.
	ErrInvalidRepo = errors.New("INVALID_REPO")
	// ErrClosed is a Poller asked to watch after it was closed.
	ErrClosed = errors.New("CLOSED")
)

// RateLimitError is a service refusing more requests until Reset. It is ErrRateLimited.
type RateLimitError struct {
	Reset time.Time
}

func (e *RateLimitError) Error() string {
	return ErrRateLimited.Error() + " until " + e.Reset.UTC().Format(time.RFC3339)
}

// Is matches ErrRateLimited.
func (e *RateLimitError) Is(target error) bool { return target == ErrRateLimited }

// ID identifies a connector, such as "github".
type ID string

// Capability names what a connector can do. Each matches an interface the connector implements.
type Capability string

// The capabilities, each implemented by the interface of the same name.
const (
	CapabilityPullRequests Capability = "pull_requests"
	CapabilityChecks       Capability = "checks"
)

// Connector is an outside service. Its capabilities are separate interfaces (PullRequests, Checks)
// that the connector also implements; As finds them.
type Connector interface {
	// ID identifies the connector.
	ID() ID
	// Name is the name the app shows, such as "GitHub".
	Name() string
	// Hosts are the hosts of the remotes the connector serves, such as "github.com".
	Hosts() []string
	// Auth describes how the app obtains a credential for the connector.
	Auth() AuthMethod
	// Capabilities lists the capabilities the connector offers.
	Capabilities() []Capability
}

// As returns the capability T of c, and whether c offers it.
func As[T any](c Connector) (T, bool) {
	capability, ok := c.(T)
	return capability, ok
}
