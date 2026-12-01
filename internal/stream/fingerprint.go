package stream

import (
	"context"
	"crypto/sha256"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"sync"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
)

// StateSource reads the fingerprint of the state of a user the app holds, which a Ping asks for.
type StateSource interface {
	// Fingerprint returns the fingerprint of the state of the user, its cursor and its digest read
	// at once.
	Fingerprint(ctx context.Context, userID string) (*hubloov1.StateFingerprint, error)
}

// storeState reads the fingerprint in a unit of work of the store, so that the cursor and the
// sessions are those of one state. Every write of a session journals an event in its unit of
// work, so the digest of a user holds as long as its cursor stays: it is kept per user, and read
// again only once the cursor moved.
type storeState struct {
	store store.Store

	mu     sync.Mutex
	cached map[string]*hubloov1.StateFingerprint
}

// NewStoreStateSource returns the StateSource that reads the state of the users in st.
func NewStoreStateSource(st store.Store) StateSource {
	return &storeState{store: st, cached: map[string]*hubloov1.StateFingerprint{}}
}

func (s *storeState) Fingerprint(ctx context.Context, userID string) (*hubloov1.StateFingerprint, error) {
	var fingerprint *hubloov1.StateFingerprint
	err := s.store.Read(ctx, func(ctx context.Context, tx store.Tx) error {
		cursor, err := tx.Events().Cursor(ctx, userID)
		if err != nil {
			return fmt.Errorf("read the cursor: %w", err)
		}
		if kept := s.kept(userID); kept != nil && kept.GetCursor() == cursor {
			fingerprint = kept
			return nil
		}
		versions, err := tx.Sessions().Versions(ctx, userID)
		if err != nil {
			return fmt.Errorf("list the sessions: %w", err)
		}
		active := slices.DeleteFunc(slices.Clone(versions), func(v session.Version) bool { return v.Archived })
		fingerprint = &hubloov1.StateFingerprint{
			Cursor: cursor, Sessions: VersionsDigest(versions), ActiveSessions: VersionsDigest(active),
		}
		return nil
	})
	if err != nil {
		return nil, fmt.Errorf("fingerprint the state: %w", err)
	}
	s.keep(userID, fingerprint)
	return &hubloov1.StateFingerprint{
		Cursor: fingerprint.GetCursor(), Sessions: fingerprint.GetSessions(),
		ActiveSessions: fingerprint.GetActiveSessions(),
	}, nil
}

func (s *storeState) kept(userID string) *hubloov1.StateFingerprint {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.cached[userID]
}

// keep remembers fingerprint for the user, unless a later one is kept already.
func (s *storeState) keep(userID string, fingerprint *hubloov1.StateFingerprint) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.cached[userID].GetCursor() <= fingerprint.GetCursor() {
		s.cached[userID] = fingerprint
	}
}

// VersionsDigest returns the digest of the sessions that StateFingerprint describes, from their
// versions in any order: the app computes the same from the sessions it holds.
func VersionsDigest(versions []session.Version) []byte {
	if !slices.IsSortedFunc(versions, compareVersions) {
		versions = slices.SortedFunc(slices.Values(versions), compareVersions)
	}
	hash := sha256.New()
	for _, v := range versions {
		_, _ = hash.Write([]byte(v.ID + "\n" + strconv.FormatInt(v.UpdateTime.UnixNano(), 10) + "\n"))
	}
	return hash.Sum(nil)
}

// SessionsDigest is VersionsDigest of sessions.
func SessionsDigest(sessions []*hubloov1.Session) []byte {
	versions := make([]session.Version, 0, len(sessions))
	for _, sess := range sessions {
		versions = append(versions, session.Version{ID: sess.GetId(), UpdateTime: sess.GetUpdateTime().AsTime()})
	}
	return VersionsDigest(versions)
}

func compareVersions(a, b session.Version) int {
	return strings.Compare(a.ID, b.ID)
}
