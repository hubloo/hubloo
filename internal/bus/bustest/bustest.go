// Package bustest is the contract every implementation of bus.Bus passes.
package bustest

import (
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Event returns the frame of the durable event seq, enough to tell frames apart.
func Event(seq int64) *hubloov1.ServerFrame {
	return &hubloov1.ServerFrame{Frame: &hubloov1.ServerFrame_Event{Event: &hubloov1.Event{Seq: seq}}}
}

// Run checks the contract of the bus newBus returns with subscriptions of buffer frames.
func Run(t *testing.T, newBus func(buffer int) bus.Bus) {
	t.Helper()
	t.Run("delivers in order to every subscriber of the user", func(t *testing.T) {
		b := newBus(8)
		first, second := b.Subscribe("usr_a"), b.Subscribe("usr_a")
		defer first.Close()
		defer second.Close()

		for seq := range int64(3) {
			b.Publish("usr_a", Event(seq+1))
		}

		for _, sub := range []bus.Subscription{first, second} {
			assert.Equal(t, []int64{1, 2, 3}, receive(t, sub, 3))
		}
	})

	t.Run("never delivers the frames of another user", func(t *testing.T) {
		b := newBus(8)
		other := b.Subscribe("usr_b")
		defer other.Close()

		b.Publish("usr_a", Event(1))
		b.Publish("usr_b", Event(2))

		assert.Equal(t, []int64{2}, receive(t, other, 1))
		assert.Empty(t, other.Frames())
	})

	t.Run("publishes to nobody without failing", func(_ *testing.T) {
		newBus(8).Publish("usr_a", Event(1))
	})

	t.Run("closes the frames of a closed subscription", func(t *testing.T) {
		b := newBus(8)
		sub := b.Subscribe("usr_a")

		sub.Close()
		sub.Close()
		b.Publish("usr_a", Event(1))

		_, open := <-sub.Frames()
		assert.False(t, open)
		require.NoError(t, sub.Err())
	})

	t.Run("drops a subscriber that falls behind and tells it", func(t *testing.T) {
		b := newBus(2)
		slow, fast := b.Subscribe("usr_a"), b.Subscribe("usr_a")
		defer fast.Close()

		for seq := range int64(3) {
			b.Publish("usr_a", Event(seq+1))
			assert.Equal(t, []int64{seq + 1}, receive(t, fast, 1))
		}

		assert.Equal(t, []int64{1, 2}, receive(t, slow, 2))
		_, open := <-slow.Frames()
		assert.False(t, open)
		require.ErrorIs(t, slow.Err(), bus.ErrOverflow)
		slow.Close()
		require.ErrorIs(t, slow.Err(), bus.ErrOverflow)
	})

	t.Run("never blocks a publisher on a stuck subscriber", func(t *testing.T) {
		b := newBus(1)
		stuck := b.Subscribe("usr_a")
		defer stuck.Close()
		done := make(chan struct{})

		go func() {
			defer close(done)
			for seq := range int64(10_000) {
				b.Publish("usr_a", Event(seq))
			}
		}()

		select {
		case <-done:
		case <-time.After(5 * time.Second):
			require.Fail(t, "the publisher waited for the subscriber")
		}
	})

	t.Run("bears concurrent publishers and subscribers", func(t *testing.T) {
		b := newBus(64)
		var wg sync.WaitGroup
		for i := range 8 {
			userID := "usr_" + strconv.Itoa(i%2)
			wg.Go(func() {
				for seq := range int64(200) {
					b.Publish(userID, Event(seq))
				}
			})
			wg.Go(func() {
				for range 20 {
					sub := b.Subscribe(userID)
					for range len(sub.Frames()) {
						<-sub.Frames()
					}
					sub.Close()
				}
			})
		}
		wg.Wait()
	})
}

// receive reads n frames of sub and returns their sequences.
func receive(t *testing.T, sub bus.Subscription, n int) []int64 {
	t.Helper()
	seqs := make([]int64, 0, n)
	for range n {
		select {
		case frame, open := <-sub.Frames():
			require.True(t, open, "the subscription ended early")
			seqs = append(seqs, frame.GetEvent().GetSeq())
		case <-time.After(5 * time.Second):
			require.Fail(t, "no frame arrived")
		}
	}
	return seqs
}
