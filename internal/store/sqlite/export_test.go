package sqlite

import "time"

// SetSlowUnit makes a unit of work slow past d for the time of a test.
func SetSlowUnit(d time.Duration) (restore func()) {
	previous := slowUnit
	slowUnit = d
	return func() { slowUnit = previous }
}
