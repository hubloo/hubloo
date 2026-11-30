package connector

import (
	"fmt"
	"strings"
)

// Registry finds the connector serving a repository.
type Registry interface {
	// For returns the connector serving repo, ErrNoConnector when none does.
	For(repo RepoRef) (Connector, error)
	// Connectors lists the connectors, in the order they were given.
	Connectors() []Connector
}

type registry struct {
	connectors []Connector
	byHost     map[string]Connector
}

// NewRegistry returns the registry of connectors. When two serve the same host, the first wins.
func NewRegistry(connectors ...Connector) Registry {
	r := &registry{connectors: connectors, byHost: map[string]Connector{}}
	for _, c := range connectors {
		for _, host := range c.Hosts() {
			host = strings.ToLower(host)
			if _, taken := r.byHost[host]; !taken {
				r.byHost[host] = c
			}
		}
	}
	return r
}

func (r *registry) For(repo RepoRef) (Connector, error) {
	c, ok := r.byHost[strings.ToLower(repo.Host)]
	if !ok {
		return nil, fmt.Errorf("%w: %s", ErrNoConnector, repo)
	}
	return c, nil
}

func (r *registry) Connectors() []Connector {
	return append([]Connector(nil), r.connectors...)
}
