package machine

import (
	"context"
	"errors"
	"fmt"
	"os"
	"runtime"
	"strings"
	"time"

	"github.com/hubloo/hubloo/pkg/kit/system"
)

// scutil reads the configuration of a mac, its ComputerName among it.
const scutil = "/usr/sbin/scutil"

// computerNameTimeout bounds scutil, so a stuck configuration daemon never holds a request.
const computerNameTimeout = 2 * time.Second

var errNoComputerName = errors.New("no computer name")

// SystemName returns the Hostname that reads the name the user gave the machine: on darwin its
// ComputerName ("Studio de Maxime"), the one the app shows, rather than its hostname; the hostname
// elsewhere, or when the ComputerName cannot be read.
func SystemName(sys system.System) Hostname {
	return func() (string, error) {
		return systemName(runtime.GOOS, computerName(sys), os.Hostname)
	}
}

func systemName(goos string, computer, hostname Hostname) (string, error) {
	if goos == "darwin" {
		if name, err := computer(); err == nil {
			return name, nil
		}
	}
	return hostname()
}

func computerName(sys system.System) Hostname {
	return func() (string, error) {
		ctx, cancel := context.WithTimeout(context.Background(), computerNameTimeout)
		defer cancel()
		out, err := sys.Output(ctx, scutil, "--get", "ComputerName")
		if err != nil {
			return "", fmt.Errorf("read the computer name: %w", err)
		}
		name := strings.TrimSpace(string(out))
		if name == "" {
			return "", errNoComputerName
		}
		return name, nil
	}
}
