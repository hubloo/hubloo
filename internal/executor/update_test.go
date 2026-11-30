package executor_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/executor"
)

func TestEveryUpdateIsAnUpdate(t *testing.T) {
	updates := []executor.Update{
		executor.ExecutorSessionKnown{},
		executor.ItemUpserted{},
		executor.Live{},
		executor.StateChanged{},
		executor.PermissionPending{},
		executor.PermissionResolved{},
		executor.ModeChanged{},
		executor.TurnEnded{},
		executor.Tasks{},
		executor.Usage{},
		executor.Limits{},
		executor.Exited{},
	}

	assert.Len(t, updates, 12)
}
