package transport

import "time"

// SetIdleTimeout sets the idle timeout of the servers Serve starts until the test ends, and
// returns the function that sets it back.
func SetIdleTimeout(d time.Duration) func() {
	before := idleTimeout
	idleTimeout = d
	return func() { idleTimeout = before }
}
