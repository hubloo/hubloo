// Package connectortest is the contract every Connector passes.
package connectortest

import (
	"slices"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/connector"
)

// Run checks that c describes itself and offers exactly the capabilities it declares.
func Run(t *testing.T, c connector.Connector) {
	t.Helper()
	require.NotNil(t, c)
	assert.NotEmpty(t, c.ID(), "a connector has an identifier")
	assert.NotEmpty(t, c.Name(), "a connector has a name")
	assert.NotEmpty(t, c.Hosts(), "a connector serves at least one host")

	auth := c.Auth()
	require.NotNil(t, auth, "a connector says how to authenticate")
	assert.NotEmpty(t, auth.Kind())
	assert.NotEmpty(t, auth.CredentialKey(), "the credential has a key in the settings snapshot")
	if auth.Kind() == connector.AuthDeviceFlow {
		flow, ok := auth.(connector.DeviceFlow)
		require.True(t, ok, "a device flow method is a DeviceFlow")
		assert.NotEmpty(t, flow.DeviceCodeURL)
		assert.NotEmpty(t, flow.TokenURL)
	}

	declared := c.Capabilities()
	_, pulls := connector.As[connector.PullRequests](c)
	_, checks := connector.As[connector.Checks](c)
	assert.Equal(t, pulls, slices.Contains(declared, connector.CapabilityPullRequests),
		"pull requests are declared if and only if implemented")
	assert.Equal(t, checks, slices.Contains(declared, connector.CapabilityChecks),
		"checks are declared if and only if implemented")
}
