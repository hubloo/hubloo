package osfs

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/directory"
)

func TestAnyOtherFailureOfTheFileSystemIsLeftAsItIs(t *testing.T) {
	failure := errors.New("input/output error")

	require.Equal(t, failure, classify(failure))
}

// A listing a sleeping mount holds answers once its context is done, without waiting for it.
func TestAListingHeldByTheFileSystemStopsWithItsContext(t *testing.T) {
	release := make(chan struct{})
	t.Cleanup(func() { close(release) })
	started := make(chan struct{})
	d := &disk{read: func(string) (directory.Listing, error) {
		close(started)
		<-release
		return directory.Listing{}, nil
	}}
	ctx, cancel := context.WithCancel(t.Context())
	go func() {
		<-started
		cancel()
	}()

	_, err := d.List(ctx, "/Volumes/asleep")

	require.ErrorIs(t, err, context.Canceled)
}
