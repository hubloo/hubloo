package install_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/install"
)

func TestNetworkValidate(t *testing.T) {
	for name, tc := range map[string]struct {
		network install.Network
		valid   bool
	}{
		"off":                  {network: install.Network{}, valid: true},
		"off by name":          {network: install.Network{Mode: install.ModeOff}, valid: true},
		"mtls":                 {network: install.Network{Mode: install.ModeMTLS}, valid: true},
		"mtls with everything": {network: install.Network{Mode: install.ModeMTLS, Address: "100.96.140.41:7443", PublicURL: "https://100.96.140.41:7443"}, valid: true},
		"cloudflare":           {network: install.Network{Mode: install.ModeCloudflare, Address: ":8080", PublicURL: "https://hubloo.example.com"}, valid: true},
		"unknown mode":         {network: install.Network{Mode: "tailscale"}},
		"address while off":    {network: install.Network{Address: ":7443"}},
		"public URL while off": {network: install.Network{PublicURL: "https://example.com"}},
		"no port":              {network: install.Network{Mode: install.ModeMTLS, Address: "100.96.140.41"}},
		"empty port":           {network: install.Network{Mode: install.ModeMTLS, Address: "100.96.140.41:"}},
		"port not a number":    {network: install.Network{Mode: install.ModeMTLS, Address: ":abc"}},
		"port out of range":    {network: install.Network{Mode: install.ModeCloudflare, Address: ":70000"}},
		"port 0":               {network: install.Network{Mode: install.ModeMTLS, Address: ":0"}},
		"plain http":           {network: install.Network{Mode: install.ModeMTLS, PublicURL: "http://100.96.140.41:7443"}},
		"no host":              {network: install.Network{Mode: install.ModeCloudflare, PublicURL: "https://"}},
		"not a URL":            {network: install.Network{Mode: install.ModeCloudflare, PublicURL: "https://%zz"}},
	} {
		t.Run(name, func(t *testing.T) {
			err := tc.network.Validate()

			if tc.valid {
				require.NoError(t, err)
			} else {
				require.ErrorIs(t, err, install.ErrInvalidNetwork)
			}
		})
	}
}

func TestNetworkValidateTakesTheAddressesTheServiceTakes(t *testing.T) {
	// The service takes the port 0 too, which its tests listen on, but an installed service must
	// listen where the apps can reach it.
	portZero := map[string]bool{":0": true, "127.0.0.1:0": true}
	for _, address := range []string{
		":7443", "100.96.140.41:7443", "[::1]:7443", ":0", "127.0.0.1:0", ":65535",
		"7443", "100.96.140.41", "100.96.140.41:", ":abc", ":-1", ":+80", ":65536", ":00",
	} {
		for _, mode := range []install.Mode{install.ModeMTLS, install.ModeCloudflare} {
			service := config.Config{Network: config.Network(mode), NetworkAddress: address}.Validate()

			installed := install.Network{Mode: mode, Address: address}.Validate()

			assert.Equal(t, service == nil && !portZero[address], installed == nil,
				"%s %q: the service says %v, install %v", mode, address, service, installed)
		}
	}
}

func TestNetworkEnvironmentRoundTrips(t *testing.T) {
	for _, network := range []install.Network{
		{Mode: install.ModeOff},
		{Mode: install.ModeMTLS},
		{Mode: install.ModeMTLS, Address: ":7443", PublicURL: "https://100.96.140.41:7443"},
		{Mode: install.ModeCloudflare, Address: ":8080", PublicURL: "https://hubloo.example.com"},
	} {
		assert.Equal(t, network, install.NetworkOf(network.Environment()))
	}
	assert.Empty(t, install.Network{}.Environment(), "off sets nothing")
	assert.Equal(t, map[string]string{"HUBLOO_NETWORK": "mtls"}, install.Network{Mode: install.ModeMTLS}.Environment())
}

func TestNetworkDescribesItself(t *testing.T) {
	assert.Equal(t, ":7443", install.Network{}.ListenAddress())
	assert.Equal(t, "10.0.0.2:9000", install.Network{Address: "10.0.0.2:9000"}.ListenAddress())
	assert.True(t, install.Network{}.Off())
	assert.False(t, install.Network{Mode: install.ModeCloudflare}.Off())
	assert.Equal(t, "mtls on 10.0.0.2:9000, reached at https://10.0.0.2:9000",
		install.Network{Mode: install.ModeMTLS, Address: "10.0.0.2:9000", PublicURL: "https://10.0.0.2:9000"}.String())
}
