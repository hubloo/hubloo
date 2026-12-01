package sqlitetest

import (
	"slices"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
)

// flowTakes is how many times the flow of the writes is measured before it fails: a stall of a
// busy machine (an fsync, the scheduler) may hold a write once, while a work holding the write lock
// all along holds one in every take.
const flowTakes = 2

// AssertWritesFlowed fails the test unless, in one of flowTakes takes of measure, every write made
// while a long work ran waited less than a bound. measure sets the work up anew, runs it while it
// writes, and returns how long each write waited and the bound; its other checks fail the test at
// once.
func AssertWritesFlowed(t *testing.T, measure func(t *testing.T) (waits []time.Duration, bound time.Duration)) {
	t.Helper()
	for take := 1; ; take++ {
		waits, bound := measure(t)
		if !assert.NotEmpty(t, waits, "a write went through while the work ran") {
			return
		}
		longest := slices.Max(waits)
		t.Logf("take %d: the longest of %d writes waited %s, the bound is %s", take, len(waits), longest, bound)
		if longest < bound {
			return
		}
		if take == flowTakes {
			assert.Less(t, longest, bound, "a write waited for the work in every take")
			return
		}
	}
}
