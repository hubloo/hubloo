package remember

import "time"

// SetStatusTimeout bounds the runs of remember status of c, a CLI of New or NewForShell.
func SetStatusTimeout(c CLI, timeout time.Duration) {
	c.(*cli).options.StatusTimeout = timeout
}
