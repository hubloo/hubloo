package sessionservice

import (
	"context"
	"slices"
	"strings"
	"unicode"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	kittext "github.com/hubloo/hubloo/pkg/kit/text"
)

// MaxTitleLength is the most characters a title the user gives a session holds.
const MaxTitleLength = 200

// fallbackTitleLength bounds, in characters, the title a session is given from its first message.
const fallbackTitleLength = 60

// fallbackTitle names a session after the first message of its user, for an agent that did not
// name it: the first line that holds a word, its spaces folded, cut at a word boundary within
// fallbackTitleLength characters and marked by an ellipsis when cut.
func fallbackTitle(text string) string {
	var line string
	for l := range strings.SplitSeq(text, "\n") {
		if line = strings.Join(strings.Fields(l), " "); line != "" {
			break
		}
	}
	if kittext.Fits(line, fallbackTitleLength) {
		return line
	}
	cut := kittext.Head(line, fallbackTitleLength-1)
	if i := strings.LastIndexFunc(cut, unicode.IsSpace); i >= 0 && kittext.Length(cut[:i]) > fallbackTitleLength/2 {
		cut = cut[:i]
	}
	return strings.TrimRightFunc(cut, func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsPunct(r)
	}) + "…"
}

// firstMessage returns the text of the first message of the user that reached the conversation
// among items, the oldest first; "" when there is none. One sent in place of the user names nothing.
func firstMessage(items []*hubloov1.Item) string {
	for _, it := range items {
		if m := it.GetUserMessage(); m != nil && !m.GetQueued() && m.GetSender() == nil && strings.TrimSpace(m.GetText()) != "" {
			return m.GetText()
		}
	}
	return ""
}

// openedForUser tells whether items hold a message sent in place of the user, as the one the service
// starts an agent with before the user said anything.
func openedForUser(items []*hubloov1.Item) bool {
	return slices.ContainsFunc(items, func(it *hubloov1.Item) bool { return it.GetUserMessage().GetSender() != nil })
}

// nameUntitled names after its first message a session whose agent ended a turn without naming
// it, as in plan mode or when told to use no other tool.
func (s *service) nameUntitled(ctx context.Context, lr *liveRun) error {
	sess, err := s.sessions.Get(ctx, lr.userID, lr.sessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if sess.GetTitle() != "" {
		return nil
	}
	return s.journal.run(ctx, lr.userID, func(w *work) error {
		sess, err := w.get(lr.sessionID)
		if err != nil || sess.GetTitle() != "" {
			return err
		}
		// The whole conversation is read: a rewind withdraws items but keeps their positions, so its
		// first message may come after any number of them. A session is read so only while untitled.
		items, err := w.conversation(lr.sessionID)
		if err != nil {
			return err
		}
		title := fallbackTitle(firstMessage(items))
		if title == "" {
			return nil
		}
		sess.Title = title
		return w.update(sess)
	})
}

// untitle takes its title from a session.
func (w *work) untitle(sessionID string) error {
	sess, err := w.get(sessionID)
	if err != nil || sess.GetTitle() == "" {
		return err
	}
	sess.Title = ""
	return w.update(sess)
}

// forkTitle is the title of a fork of source before the message of the user clientMessageID: the
// title of source, or for an untitled one, the title its first message gives, when the fork keeps
// it.
func (w *work) forkTitle(source *hubloov1.Session, clientMessageID string) (string, error) {
	if source.GetTitle() != "" {
		return source.GetTitle(), nil
	}
	before, _, err := w.split(source.GetId(), clientMessageID)
	if err != nil {
		return "", err
	}
	return fallbackTitle(firstMessage(before)), nil
}
