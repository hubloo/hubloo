// Package bus carries the frames of the stream from what produces them to the connections of their
// user, live: what a subscriber misses it replays from the journal of events.
package bus

import (
	"errors"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// ErrOverflow ends a subscription that fell too far behind: its client reconnects and replays what
// it missed instead of holding back the publishers.
var ErrOverflow = errors.New("SUBSCRIBER_OVERFLOW")

// Bus publishes the frames of each user to the subscriptions of that user.
type Bus interface {
	// Publish hands frame to every subscription of the user without waiting for any of them. A
	// durable event is published once it is journaled, so that a subscriber replaying the journal
	// never misses it. The frame is shared: nobody changes it once published.
	Publish(userID string, frame *hubloov1.ServerFrame)
	// Subscribe receives the frames the user publishes from now on, until the subscription is closed.
	Subscribe(userID string) Subscription
}

// Subscription is one subscriber of the frames of a user.
type Subscription interface {
	// Frames delivers the frames in the order they were published; it is closed when the
	// subscription ends.
	Frames() <-chan *hubloov1.ServerFrame
	// Err tells why Frames was closed: ErrOverflow when the subscriber fell behind, nil when it
	// closed the subscription itself.
	Err() error
	// Close ends the subscription; it may be called more than once.
	Close()
}
