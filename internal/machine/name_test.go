package machine_test

import (
	"errors"
	"runtime"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/pkg/kit/system"
	"github.com/hubloo/hubloo/pkg/kit/system/mocks"
)

func failing() (string, error) { return "", errors.New("unreadable") }

func TestSystemNameIsTheComputerNameOnDarwin(t *testing.T) {
	got, err := machine.SystemNameOf("darwin", named("Studio de Maxime"), named("studio.local"))

	require.NoError(t, err)
	assert.Equal(t, "Studio de Maxime", got)
}

func TestSystemNameFallsBackToTheHostname(t *testing.T) {
	got, err := machine.SystemNameOf("darwin", failing, named("studio.local"))

	require.NoError(t, err)
	assert.Equal(t, "studio.local", got)
}

func TestSystemNameIsTheHostnameElsewhere(t *testing.T) {
	got, err := machine.SystemNameOf("linux", named("Studio de Maxime"), named("box"))

	require.NoError(t, err)
	assert.Equal(t, "box", got)
}

func TestSystemNameReadsThisMachine(t *testing.T) {
	got, err := machine.SystemName(system.New())()

	require.NoError(t, err)
	assert.NotEmpty(t, got)
}

func TestComputerNameRunsScutil(t *testing.T) {
	sys := mocks.NewSystem(t)
	sys.EXPECT().Output(mock.Anything, "/usr/sbin/scutil", []string{"--get", "ComputerName"}).
		Return([]byte("Studio de Maxime\n"), nil)

	got, err := machine.ComputerName(sys)()

	require.NoError(t, err)
	assert.Equal(t, "Studio de Maxime", got)
}

func TestComputerNameFails(t *testing.T) {
	for name, output := range map[string]struct {
		out []byte
		err error
	}{
		"when scutil fails":        {nil, errors.New("no scutil")},
		"when the name is missing": {[]byte("\n"), nil},
	} {
		t.Run(name, func(t *testing.T) {
			sys := mocks.NewSystem(t)
			sys.EXPECT().Output(mock.Anything, mock.Anything, mock.Anything).
				Return(output.out, output.err)

			_, err := machine.ComputerName(sys)()

			require.Error(t, err)
		})
	}
}

func TestComputerNameOfThisMachine(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("scutil only exists on darwin")
	}

	got, err := machine.ComputerName(system.New())()

	require.NoError(t, err)
	assert.NotEmpty(t, got)
}
