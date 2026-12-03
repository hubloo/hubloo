package signed

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
)

var seenAt = time.Unix(1764769200, 0)

func TestANonceIsRefusedWithinItsWindow(t *testing.T) {
	n := newNonces(time.Minute, 4)

	assert.Equal(t, nonceNew, n.add("a", seenAt))
	assert.Equal(t, nonceSeen, n.add("a", seenAt.Add(59*time.Second)))
	assert.Equal(t, nonceNew, n.add("b", seenAt.Add(59*time.Second)))
}

func TestANonceIsTakenAgainOnceItsWindowPassed(t *testing.T) {
	n := newNonces(time.Minute, 4)
	n.add("a", seenAt)

	assert.Equal(t, nonceSeen, n.add("a", seenAt.Add(time.Minute)), "the end of the window is in it")
	assert.Equal(t, nonceNew, n.add("a", seenAt.Add(time.Minute+time.Nanosecond)))
	assert.Equal(t, nonceSeen, n.add("a", seenAt.Add(time.Minute+time.Second)))
}

func TestTheNoncesRefuseANewOneWhenFull(t *testing.T) {
	n := newNonces(time.Minute, 2)
	n.add("a", seenAt)
	n.add("b", seenAt.Add(time.Second))

	assert.Equal(t, noncesFull, n.add("c", seenAt.Add(2*time.Second)))
	assert.Equal(t, nonceSeen, n.add("a", seenAt.Add(2*time.Second)))
	assert.Equal(t, noncesFull, n.add("c", seenAt.Add(time.Minute)), "a is still in its window")
	assert.Equal(t, nonceNew, n.add("c", seenAt.Add(time.Minute+time.Nanosecond)), "a forgotten makes room")
	assert.Equal(t, nonceSeen, n.add("b", seenAt.Add(time.Minute+time.Nanosecond)))
}

func TestANonceSeenAgainAfterItsWindowIsKeptUnderItsLastTime(t *testing.T) {
	n := newNonces(time.Minute, 4)
	n.add("b", seenAt.Add(10*time.Minute))
	// The clock went back: "b" holds the older entries of "a" in the queue past their window.
	n.add("a", seenAt)
	assert.Equal(t, nonceNew, n.add("a", seenAt.Add(2*time.Minute)))
	assert.Equal(t, nonceSeen, n.add("a", seenAt.Add(2*time.Minute+30*time.Second)))
	assert.Equal(t, nonceNew, n.add("a", seenAt.Add(10*time.Minute+30*time.Second)))

	assert.Equal(t, nonceSeen, n.add("a", seenAt.Add(11*time.Minute+10*time.Second)),
		"forgetting the older entries of a keeps its last")
}
