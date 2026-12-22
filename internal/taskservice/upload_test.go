package taskservice

import (
	"io"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestAFilePastItsLimitIsRefused(t *testing.T) {
	got, err := io.ReadAll(&bounded{r: strings.NewReader("1234"), left: 4})
	require.NoError(t, err)
	assert.Equal(t, "1234", string(got))

	_, err = io.ReadAll(&bounded{r: strings.NewReader("12345"), left: 4})
	require.ErrorIs(t, err, ErrFileTooLarge)
}
