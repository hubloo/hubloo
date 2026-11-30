package connector_test

import (
	"context"
	"sync"

	"github.com/hubloo/hubloo/internal/connector"
)

// fake is a connector whose answers the test sets, counting the requests.
type fake struct {
	id    connector.ID
	hosts []string

	mu     sync.Mutex
	pr     *connector.PullRequest
	prErr  error
	checks connector.CheckSummary
	chkErr error
	pulls  int
	reads  int
	// gate, when set, holds ForBranch until it is closed, whatever its context says.
	gate chan struct{}
}

func (f *fake) ID() connector.ID { return f.id }
func (f *fake) Name() string     { return string(f.id) }
func (f *fake) Hosts() []string  { return f.hosts }
func (f *fake) Auth() connector.AuthMethod {
	return connector.DeviceFlow{Key: "TOKEN", DeviceCodeURL: "https://x/code", TokenURL: "https://x/token"}
}

func (f *fake) Capabilities() []connector.Capability {
	return []connector.Capability{connector.CapabilityPullRequests, connector.CapabilityChecks}
}

func (f *fake) ForBranch(context.Context, connector.Credential, connector.RepoRef, string) (*connector.PullRequest, error) {
	f.mu.Lock()
	gate := f.gate
	f.mu.Unlock()
	if gate != nil {
		<-gate
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	f.pulls++
	if f.pr == nil {
		return nil, f.prErr
	}
	pr := *f.pr
	return &pr, f.prErr
}

func (f *fake) ForCommit(context.Context, connector.Credential, connector.RepoRef, string) (connector.CheckSummary, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.reads++
	return f.checks, f.chkErr
}

// bare is a connector offering no capability.
type bare struct{}

func (bare) ID() connector.ID { return "bare" }
func (bare) Name() string     { return "Bare" }
func (bare) Hosts() []string  { return []string{"bare.example"} }
func (bare) Auth() connector.AuthMethod {
	return connector.DeviceFlow{Key: "K", DeviceCodeURL: "u", TokenURL: "u"}
}
func (bare) Capabilities() []connector.Capability { return nil }
