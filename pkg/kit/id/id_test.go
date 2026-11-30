package id_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/pkg/kit/id"
)

func TestNewHasThePrefix(t *testing.T) {
	got, err := id.New("mch")

	require.NoError(t, err)
	assert.True(t, id.HasPrefix(got, "mch"))
	assert.False(t, id.HasPrefix(got, "ses"))
}

func TestNewIsUnique(t *testing.T) {
	first, err := id.New("ses")
	require.NoError(t, err)
	second, err := id.New("ses")
	require.NoError(t, err)

	assert.NotEqual(t, first, second)
}

func TestNewRefusesAnInvalidPrefix(t *testing.T) {
	_, err := id.New("Not A Prefix")

	require.Error(t, err)
}

func TestHasPrefixRefusesGarbage(t *testing.T) {
	assert.False(t, id.HasPrefix("garbage", "mch"))
}
