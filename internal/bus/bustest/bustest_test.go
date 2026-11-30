package bustest_test

import (
	"testing"

	"github.com/hubloo/hubloo/internal/bus/bustest"
	"github.com/hubloo/hubloo/internal/bus/memory"
)

// The contract checks itself against the bus of the service.
func TestRunPassesOnTheMemoryBus(t *testing.T) {
	bustest.Run(t, memory.New)
}
