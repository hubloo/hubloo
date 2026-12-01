// Package streamtest holds what the tests of the stream share: an in-memory journal of events, with
// the sessions it fingerprints. The contract of the journal of the service is that of its EventLog
// (internal/event/eventtest).
package streamtest

import (
	"context"
	"fmt"
	"sync"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/stream"
)

// Source is an in-memory journal of the events of each user, and the StateSource of their
// sessions.
type Source struct {
	mu              sync.Mutex
	events          map[string][]*hubloov1.Event
	last            map[string]int64
	sessions        map[string][]*hubloov1.Session
	afterErr        error
	cursorErr       error
	fingerprintErr  error
	fingerprintGate *gate
	delay           time.Duration
}

// NewSource returns an empty journal.
func NewSource() *Source {
	return &Source{
		events: map[string][]*hubloov1.Event{}, last: map[string]int64{}, sessions: map[string][]*hubloov1.Session{},
	}
}

// SetSessions makes sessions those of the user that Fingerprint sums up.
func (s *Source) SetSessions(userID string, sessions ...*hubloov1.Session) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sessions[userID] = sessions
}

// FailFingerprint makes Fingerprint answer err.
func (s *Source) FailFingerprint(err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.fingerprintErr = err
}

// gate holds the calls of Fingerprint until it opens, and tells when the first one waits.
type gate struct {
	open    chan struct{}
	waiting chan struct{}
	arrive  func()
}

// HoldFingerprint makes Fingerprint wait until release is called, as a slow read; a cancelled ctx
// ends the wait with its error. waiting is closed once a call of Fingerprint waits, so that a test
// knows the read has begun.
func (s *Source) HoldFingerprint() (waiting <-chan struct{}, release func()) {
	g := &gate{open: make(chan struct{}), waiting: make(chan struct{})}
	g.arrive = sync.OnceFunc(func() { close(g.waiting) })
	s.mu.Lock()
	defer s.mu.Unlock()
	s.fingerprintGate = g
	return g.waiting, sync.OnceFunc(func() { close(g.open) })
}

// Fingerprint returns the cursor of the user with the digest of its sessions.
func (s *Source) Fingerprint(ctx context.Context, userID string) (*hubloov1.StateFingerprint, error) {
	s.mu.Lock()
	g := s.fingerprintGate
	s.mu.Unlock()
	if g != nil {
		g.arrive()
		select {
		case <-g.open:
		case <-ctx.Done():
			return nil, fmt.Errorf("wait for the fingerprint: %w", ctx.Err())
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.fingerprintErr != nil {
		return nil, s.fingerprintErr
	}
	return &hubloov1.StateFingerprint{Cursor: s.last[userID], Sessions: stream.SessionsDigest(s.sessions[userID])}, nil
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
