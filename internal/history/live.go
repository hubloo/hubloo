package history

import "sync"

// LiveConversation is a conversation of a user whose imported session was shown live.
type LiveConversation struct {
	UserID string
	ID     string
	Path   string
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
