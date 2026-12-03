package launchd

import (
	"time"

	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// NewWithin returns the ServiceManager NewWith returns, looking for a stopping job every poll, for
// at most timeout.
func NewWithin(launchctl, home string, uid int, sys system.System, poll, timeout time.Duration) install.ServiceManager {
	a, _ := NewWith(launchctl, home, uid, sys).(*agents)
	a.poll, a.timeout = poll, timeout
	return a
}
