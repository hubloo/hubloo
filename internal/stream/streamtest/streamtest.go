// Package streamtest holds what the tests of the stream share: an in-memory journal of events and
// the contract every stream.EventSource passes.
package streamtest

import (
	"context"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/stream"
)

// Source is an in-memory journal of the events of each user.
type Source struct {
	mu        sync.Mutex
	events    map[string][]*hubloov1.Event
	last      map[string]int64
	afterErr  error
	cursorErr error
	delay     time.Duration
}

// NewSource returns an empty journal.
func NewSource() *Source {
	return &Source{events: map[string][]*hubloov1.Event{}, last: map[string]int64{}}
}

// Append journals the next event of the user and returns it.
func (s *Source) Append(userID string) *hubloov1.Event {
	return s.AppendItem(userID, nil)
}

// AppendItem journals the next event of the user, the change of item when it is not nil, and
// returns it.
func (s *Source) AppendItem(userID string, item *hubloov1.Item) *hubloov1.Event {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.last[userID]++
	event := &hubloov1.Event{Seq: s.last[userID], Time: timestamppb.Now()}
	if item != nil {
		event.Change = &hubloov1.Event_Item{Item: item}
	}
	s.events[userID] = append(s.events[userID], event)
	return event
}

// Prune forgets the events of the user up to the sequence upTo, as a journal that keeps a window.
func (s *Source) Prune(userID string, upTo int64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	kept := s.events[userID][:0]
	for _, event := range s.events[userID] {
		if event.GetSeq() > upTo {
			kept = append(kept, event)
		}
	}
	s.events[userID] = kept
}

// FailAfter makes After answer err.
func (s *Source) FailAfter(err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.afterErr = err
}

// FailCursor makes Cursor answer err.
func (s *Source) FailCursor(err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.cursorErr = err
}

// SlowAfter makes each call of After take d, as a journal on a busy disk; a cancelled ctx ends the
// wait with its error.
func (s *Source) SlowAfter(d time.Duration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.delay = d
}

// After returns at most limit events of the user after the sequence after.
func (s *Source) After(ctx context.Context, userID string, after int64, limit int) ([]*hubloov1.Event, error) {
	s.mu.Lock()
	delay := s.delay
	s.mu.Unlock()
	if delay > 0 {
		select {
		case <-time.After(delay):
		case <-ctx.Done():
			return nil, fmt.Errorf("wait for the journal: %w", ctx.Err())
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.afterErr != nil {
		return nil, s.afterErr
	}
	var page []*hubloov1.Event
	for _, event := range s.events[userID] {
		if len(page) == limit {
			break
		}
		if event.GetSeq() > after {
			page = append(page, event)
		}
	}
	return page, nil
}

// Cursor returns the sequence of the last event of the user.
func (s *Source) Cursor(_ context.Context, userID string) (int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cursorErr != nil {
		return 0, s.cursorErr
	}
	return s.last[userID], nil
}

// RunEventSource checks the contract of the EventSource newSource returns after journaling one event
// for each user of journal, in that order.
func RunEventSource(t *testing.T, newSource func(t *testing.T, journal []string) stream.EventSource) {
	t.Helper()
	t.Run("answers the last sequence of each user", func(t *testing.T) {
		source := newSource(t, []string{"usr_a", "usr_a", "usr_b", "usr_a"})

		for userID, want := range map[string]int64{"usr_a": 3, "usr_b": 1, "usr_none": 0} {
			got, err := source.Cursor(t.Context(), userID)
			require.NoError(t, err)
			assert.Equal(t, want, got, userID)
		}
	})

	t.Run("numbers the events of each user from 1 without gap", func(t *testing.T) {
		source := newSource(t, []string{"usr_a", "usr_b", "usr_a", "usr_b", "usr_b", "usr_a", "usr_b"})

		a, err := source.After(t.Context(), "usr_a", 0, 10)
		require.NoError(t, err)
		b, err := source.After(t.Context(), "usr_b", 0, 10)
		require.NoError(t, err)

		assert.Equal(t, []int64{1, 2, 3}, seqs(a))
		assert.Equal(t, []int64{1, 2, 3, 4}, seqs(b))
	})

	t.Run("returns the events after a sequence in pages", func(t *testing.T) {
		source := newSource(t, []string{"usr_a", "usr_a", "usr_a", "usr_a", "usr_a"})

		first, err := source.After(t.Context(), "usr_a", 0, 2)
		require.NoError(t, err)
		rest, err := source.After(t.Context(), "usr_a", 2, 10)
		require.NoError(t, err)

		assert.Equal(t, []int64{1, 2}, seqs(first))
		assert.Equal(t, []int64{3, 4, 5}, seqs(rest))
	})

	t.Run("returns nothing after the last event", func(t *testing.T) {
		source := newSource(t, []string{"usr_a", "usr_a"})

		got, err := source.After(t.Context(), "usr_a", 2, 10)

		require.NoError(t, err)
		assert.Empty(t, got)
	})

	t.Run("never returns the events of another user", func(t *testing.T) {
		source := newSource(t, []string{"usr_b", "usr_a", "usr_b", "usr_a", "usr_b"})

		got, err := source.After(t.Context(), "usr_a", 0, 10)

		require.NoError(t, err)
		assert.Equal(t, []int64{1, 2}, seqs(got))
	})
}

func seqs(events []*hubloov1.Event) []int64 {
	out := make([]int64, 0, len(events))
	for _, event := range events {
		out = append(out, event.GetSeq())
	}
	return out
}
