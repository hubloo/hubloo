package history

import "sync"

// LiveConversation is a conversation of a user whose imported session was shown live.
type LiveConversation struct {
	UserID string
	ID     string
	Path   string
	// SessionID is the imported session of the conversation.
	SessionID string
}

// LiveSet holds the conversations whose imported session was journaled live, whatever import
// brought them in: whoever shows a session live adds its conversation, and the following of the
// history looks at them again until they stop growing, to show them no longer live. A session
// shown live that nobody looks at again would stay read-only in the app.
type LiveSet struct {
	mu    sync.Mutex
	convs map[LiveConversation]struct{}
}

// NewLiveSet returns an empty LiveSet.
func NewLiveSet() *LiveSet {
	return &LiveSet{convs: map[LiveConversation]struct{}{}}
}

// Add records that the session of the conversation was shown live.
func (l *LiveSet) Add(conv LiveConversation) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.convs[conv] = struct{}{}
}

// Remove records that the session of the conversation was shown no longer live.
func (l *LiveSet) Remove(conv LiveConversation) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.convs, conv)
}

// Forget forgets the conversation of the user, whatever session showed it live: its session is
// gone.
func (l *LiveSet) Forget(userID, id string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	for conv := range l.convs {
		if conv.UserID == userID && conv.ID == id {
			delete(l.convs, conv)
		}
	}
}

// List returns the conversations shown live, in no order.
func (l *LiveSet) List() []LiveConversation {
	l.mu.Lock()
	defer l.mu.Unlock()
	convs := make([]LiveConversation, 0, len(l.convs))
	for conv := range l.convs {
		convs = append(convs, conv)
	}
	return convs
}

// Sessions returns the identifiers of the sessions of the user shown live.
func (l *LiveSet) Sessions(userID string) map[string]bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	sessions := map[string]bool{}
	for conv := range l.convs {
		if conv.UserID == userID {
			sessions[conv.SessionID] = true
		}
	}
	return sessions
}
