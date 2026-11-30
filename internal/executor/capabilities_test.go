package executor_test

import (
	"errors"
	"fmt"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/executor"
)

func TestARefusalIsErrRefusedWithItsReason(t *testing.T) {
	refusal := fmt.Errorf("rewind the session: %w", &executor.RefusalError{Reason: "no message m9 of the user"})

	require.ErrorIs(t, refusal, executor.ErrRefused)
	require.EqualError(t, refusal, "rewind the session: EXECUTOR_REFUSED: no message m9 of the user")
	assert.Equal(t, "no message m9 of the user", executor.RefusalReason(refusal))
	assert.Empty(t, executor.RefusalReason(fmt.Errorf("rewind: %w", executor.ErrRefused)))
	assert.NotErrorIs(t, errors.New("EXECUTOR_REFUSED"), executor.ErrRefused)
}
