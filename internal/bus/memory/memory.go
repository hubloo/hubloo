// Package memory is the bus of a single process: the frames go from publisher to subscriber
// through bounded channels.
package memory

import (
	"sync"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/bus"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Buffer is how many frames a subscription holds before it is dropped. It covers the bursts of the
// text an agent writes while the connection catches up, and bounds the memory of a stuck client.
const Buffer = 1024

// Module provides the in-memory Bus.
var Module = fx.Module("memory", fx.Provide(func() bus.Bus { return New(Buffer) }))

type memory struct {
	buffer int
	// mu guards subscribers and every send to or close of their channels, so that no frame is sent
	// on a closed channel.
	mu          sync.Mutex
	subscribers map[string]map[*subscription]struct{}
}

// New returns a bus whose subscriptions hold buffer frames each.
func New(buffer int) bus.Bus {
	return &memory{buffer: max(buffer, 1), subscribers: map[string]map[*subscription]struct{}{}}
}

func (m *memory) Publish(userID string, frame *hubloov1.ServerFrame) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for sub := range m.subscribers[userID] {
		select {
		case sub.frames <- frame:
		default:
			m.remove(sub, bus.ErrOverflow)
		}
	}
}

func (m *memory) Subscribe(userID string) bus.Subscription {
	sub := &subscription{bus: m, userID: userID, frames: make(chan *hubloov1.ServerFrame, m.buffer)}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.subscribers[userID] == nil {
		m.subscribers[userID] = map[*subscription]struct{}{}
	}
	m.subscribers[userID][sub] = struct{}{}
	return sub
}

// remove ends sub with err; the caller holds mu.
func (m *memory) remove(sub *subscription, err error) {
	subs, ok := m.subscribers[sub.userID]
	if !ok {
		return
	}
	if _, ok := subs[sub]; !ok {
		return
	}
	delete(subs, sub)
	if len(subs) == 0 {
		delete(m.subscribers, sub.userID)
	}
	sub.err = err
	close(sub.frames)
}

type subscription struct {
	bus    *memory
	userID string
	frames chan *hubloov1.ServerFrame
	// err is written under the mutex of the bus, before frames is closed.
	err error
}

func (s *subscription) Frames() <-chan *hubloov1.ServerFrame {
	return s.frames
}

func (s *subscription) Err() error {
	s.bus.mu.Lock()
	defer s.bus.mu.Unlock()
	return s.err
}

func (s *subscription) Close() {
	s.bus.mu.Lock()
	defer s.bus.mu.Unlock()
	s.bus.remove(s, nil)
}
