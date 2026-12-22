package sessionservice

import (
	"context"
	"errors"
	"fmt"
	"os"
	"regexp"
	"time"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/worksite"
)

const (
	// placeTimeout bounds the preparation of the worksite of a new session behind the answer that
	// created it: the first clone of its repository included.
	placeTimeout = 30 * time.Minute
	// releaseTimeout bounds letting the worksite of a session go, behind the answer of its archive
	// or its deletion.
	releaseTimeout = 2 * time.Minute
)

// The codes of the notices of the worksites, when the provider gave no code of its own.
const (
	// CodeWorksiteDeclined: the provider meant to prepare the worksite of the session failed.
	CodeWorksiteDeclined = "WORKSITE_DECLINED"
	// CodeWorksiteRenewed: the worksite of the session and its branch were gone, and its agent works
	// in a new one from the default branch of its repository.
	CodeWorksiteRenewed = "WORKSITE_RENEWED"
	// CodeWorksiteFromOrigin: the worksite of a copy starts from the branch of its source as the
	// origin has it.
	CodeWorksiteFromOrigin = "WORKSITE_FROM_ORIGIN"
)

// ErrWorksiteUnavailable is the start of an agent whose worksite cannot be given again and whose
// folder is gone: it never starts in the folder of the user instead.
var ErrWorksiteUnavailable = errors.New("WORKSITE_UNAVAILABLE")

// ErrWorksiteNotReleased is a worksite its provider failed to let go, as the user discards what it
// kept: it says the code of why, never the text of the provider.
var ErrWorksiteNotReleased = errors.New("WORKSITE_NOT_RELEASED")

// stableCode matches the text of a domain error: a stable code in SCREAMING_SNAKE_CASE.
var stableCode = regexp.MustCompile(`^[A-Z][A-Z0-9]*(_[A-Z0-9]+)+$`)

// codeOf returns the stable code err carries, the first met from the outside in; fallback when it
// carries none. Only the code ever reaches a conversation or a log: the text of a provider may
// name a folder, or an origin with its credentials.
func codeOf(err error, fallback string) string {
	if err == nil {
		return fallback
	}
	if stableCode.MatchString(err.Error()) {
		return err.Error()
	}
	switch e := err.(type) { //nolint:errorlint // walks the tree of err itself
	case interface{ Unwrap() error }:
		return codeOf(e.Unwrap(), fallback)
	case interface{ Unwrap() []error }:
		for _, inner := range e.Unwrap() {
			if code := codeOf(inner, ""); code != "" {
				return code
			}
		}
	}
	return fallback
}

// siteOf returns the site of a session as its provider knows it: its worksite, else its folder.
func siteOf(sess *hubloov1.Session) worksite.Site {
	w := sess.GetWorksite()
	if w == nil {
		return worksite.Site{Dir: sess.GetCwd()}
	}
	return worksite.Site{
		Provider: w.GetProvider(), Name: w.GetName(), Repository: w.GetRepository(), Dir: w.GetDir(),
		Branch: w.GetBranch(),
	}
}

// worksiteOf returns the worksite a session keeps of a site; nil for its folder.
func worksiteOf(site worksite.Site) *hubloov1.Worksite {
	if site.Provider == "" {
		return nil
	}
	return &hubloov1.Worksite{
		Provider: site.Provider, Name: site.Name, Repository: site.Repository, Dir: site.Dir, Branch: site.Branch,
	}
}

// requestOf is what a provider is asked for the site of a session: named after the session, from
// the folder its user chose, where its user chose to work when they did.
func requestOf(sess *hubloov1.Session) worksite.Request {
	return worksite.Request{
		Name: sess.GetId(), Folder: session.ResolveFolder(sess.GetCwd()), Choice: sess.GetSettings().Worksite,
	}
}

// keptSite tells whether a session let its worksite go and its provider kept it, for the work it
// holds: its inspector shows why, and offers to discard it, even once the session is archived.
func keptSite(sess *hubloov1.Session) bool {
	w := sess.GetWorksite()
	return w.GetKept() != "" && !w.GetReleased()
}

// workingFolder is the folder the agent of a session works in when it starts: its worksite while
// the session holds it, else its folder.
func workingFolder(sess *hubloov1.Session) string {
	if w := sess.GetWorksite(); w.GetDir() != "" && !w.GetReleased() {
		return w.GetDir()
	}
	return sess.GetCwd()
}

// isDir tells whether dir is a folder that is there.
func isDir(dir string) bool {
	info, err := os.Stat(dir)
	return err == nil && info.IsDir()
}

// firstPlacing tells whether a session is prepared a worksite for the first time since the service
// started: a provider that declined is not asked again for the same session before a restart.
func (s *service) firstPlacing(sessionID string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.placed[sessionID] {
		return false
	}
	s.placed[sessionID] = true
	return true
}

// forgetPlacing lets the next start of the agent of a session ask the providers again.
func (s *service) forgetPlacing(sessionID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.placed, sessionID)
}

// place returns the site the agent of a session starts in, and keeps it on the session: the
// worksite it has, given again; for a new session whose agent never started, the site of the
// provider that serves its folder; its folder otherwise. sess gets the worksite kept. A session
// whose worksite cannot be given again starts in the worksite as it was left when its folder is
// still there; otherwise its start fails with ErrWorksiteUnavailable, never in the folder of the
// user.
func (s *service) place(ctx context.Context, userID string, sess *hubloov1.Session, started bool) (worksite.Site, error) {
	req := requestOf(sess)
	var (
		placed worksite.Placed
		err    error
	)
	switch {
	case sess.GetWorksite() != nil:
		placed, err = s.sites.Reopen(ctx, siteOf(sess), req)
	case !started && s.firstPlacing(sess.GetId()):
		placed, err = s.openSite(ctx, userID, sess, req)
	default:
		return worksite.Site{Dir: sess.GetCwd()}, nil
	}
	if err != nil {
		// Cut short, as when the service stops: the next start asks again.
		if sess.GetWorksite() == nil {
			s.forgetPlacing(sess.GetId())
		}
		return worksite.Site{}, fmt.Errorf("prepare the worksite: %w", err)
	}
	if placed.Declined != nil && sess.GetWorksite() != nil {
		return s.leftAsItWas(ctx, userID, sess, placed.Declined)
	}
	if err := s.keepSite(ctx, userID, sess, worksiteOf(placed.Site), noticeOf(placed)); err != nil {
		s.log.Error().Err(err).Str("session_id", sess.GetId()).Msg("keep the worksite of the session")
	}
	return placed.Site, nil
}

// leftAsItWas gives the agent of a session whose worksite its provider could not give again the
// worksite as it was left, saying so, when its folder is still there: the agent never moves into
// the folder of the user, whose checkout is not the one it worked in.
func (s *service) leftAsItWas(ctx context.Context, userID string, sess *hubloov1.Session, declined error) (worksite.Site, error) {
	code := codeOf(declined, CodeWorksiteDeclined)
	s.log.Warn().Str("session_id", sess.GetId()).Str("code", code).Msg("give the worksite of the session again")
	if w := sess.GetWorksite(); w.GetReleased() || !isDir(w.GetDir()) {
		return worksite.Site{}, fmt.Errorf("%w: %s", ErrWorksiteUnavailable, code)
	}
	notice := &hubloov1.Notice{
		Kind: hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_DECLINED, Code: code,
		Text: fmt.Sprintf("The worksite %s could not be given again (%s): the agent works in it as it was left.",
			sess.GetWorksite().GetName(), code),
	}
	if err := s.keepSite(ctx, userID, sess, sess.GetWorksite(), notice); err != nil {
		s.log.Error().Err(err).Str("session_id", sess.GetId()).Msg("say the worksite could not be given again")
	}
	return siteOf(sess), nil
}

// noticeOf is what the conversation of a session says of the site placed for it; nil when it is
// the one it was meant to get. It names the code of a failure, never its text.
func noticeOf(placed worksite.Placed) *hubloov1.Notice {
	switch {
	case placed.Declined != nil:
		code := codeOf(placed.Declined, CodeWorksiteDeclined)
		return &hubloov1.Notice{
			Kind: hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_DECLINED, Code: code,
			Text: fmt.Sprintf("No worksite could be prepared for this session (%s): the agent works in its folder.", code),
		}
	case placed.Site.Renewed:
		return &hubloov1.Notice{
			Kind: hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_RENEWED, Code: CodeWorksiteRenewed,
			Text: fmt.Sprintf("The worksite %s and its branch were gone: the agent works in a new one, from the default branch of %s.",
				placed.Site.Name, placed.Site.Repository),
		}
	}
	return nil
}

// keepSite records kept as the worksite of a session, and has its conversation say notice when
// not nil; sess gets the worksite kept, which the inspector is told.
func (s *service) keepSite(
	ctx context.Context, userID string, sess *hubloov1.Session, kept *hubloov1.Worksite, notice *hubloov1.Notice,
) error {
	changed := !proto.Equal(kept, sess.GetWorksite())
	if !changed && notice == nil {
		return nil
	}
	err := s.journal.run(ctx, userID, func(w *work) error {
		current, err := w.get(sess.GetId())
		if err != nil {
			return err
		}
		if notice != nil {
			if err := w.notice(sess.GetId(), notice); err != nil {
				return err
			}
		}
		if !changed {
			return nil
		}
		current.Worksite = proto.CloneOf(kept)
		return w.update(current)
	})
	if err != nil {
		return fmt.Errorf("record the worksite: %w", err)
	}
	sess.Worksite = proto.CloneOf(kept)
	if changed {
		s.follow(ctx, userID, sess)
	}
	return nil
}

// preparation is the worksite of a new session being prepared behind the answer that created it.
type preparation struct {
	ctx    context.Context //nolint:containedctx // the life of the preparation, which a command cuts
	cancel context.CancelFunc
	// done is closed once the preparation ended, the lock of the session still held for the start of
	// its agent.
	done chan struct{}
	// cut tells that a command took over the session meanwhile; guarded by the mu of the service.
	cut bool
}

// beginPreparing records the preparation of the worksite of a new session; the caller holds the
// lock of the session.
func (s *service) beginPreparing(sessionID string) *preparation {
	ctx, cancel := context.WithTimeout(s.backgroundCtx, placeTimeout)
	p := &preparation{ctx: ctx, cancel: cancel, done: make(chan struct{})}
	s.mu.Lock()
	s.preparing[sessionID] = p
	s.mu.Unlock()
	return p
}

// prepare gives a new session its worksite behind the answer that created it, before its agent
// starts: the first clone of its repository may take minutes, which the start of the agent is not
// bounded by, and which a deletion, an archive or a stop cuts short. It tells whether one did: the
// agent is then not started. The caller holds the lock of the session.
func (s *service) prepare(p *preparation, userID, sessionID string) bool {
	defer p.cancel()
	if sess, err := s.sessions.Get(p.ctx, userID, sessionID); err == nil && sess.GetWorksite() == nil {
		if _, started, err := s.sessions.ExecutorSessionID(p.ctx, userID, sessionID); err == nil && !started {
			if _, err := s.place(p.ctx, userID, sess, started); err != nil {
				s.log.Warn().Str("session_id", sessionID).Str("code", codeOf(err, CodeWorksiteDeclined)).
					Msg("prepare the worksite of a new session")
			}
		}
	}
	s.mu.Lock()
	delete(s.preparing, sessionID)
	cut := p.cut
	s.mu.Unlock()
	close(p.done)
	if cut {
		s.forgetPlacing(sessionID)
	}
	return cut
}

// cutPreparation cuts short the preparation of the worksite of a session, when one is under way, for
// a command that takes the session over: a deletion, an archive or a stop.
func (s *service) cutPreparation(sessionID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if p := s.preparing[sessionID]; p != nil {
		p.cut = true
		p.cancel()
	}
}

// waitPrepared waits, while ctx lets it, for the worksite of a new session being prepared, so that
// a message sent meanwhile waits for it without holding the lock of the session: the lock is then
// held only for the start of its agent.
func (s *service) waitPrepared(ctx context.Context, sessionID string) error {
	s.mu.Lock()
	p := s.preparing[sessionID]
	s.mu.Unlock()
	if p == nil {
		return nil
	}
	select {
	case <-p.done:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("%w: the worksite of the session is still being prepared: %w", ErrUnavailable, ctx.Err())
	}
}

// branchSite gives a duplicate or a fork of source a worksite of its own, from the branch of the
// worksite of source, and returns the session as it is then. A source working in its folder gives
// nothing: the agent of the copy is given a site when it first starts.
func (s *service) branchSite(ctx context.Context, userID string, source, copied *hubloov1.Session) *hubloov1.Session {
	if source.GetWorksite() == nil {
		return copied
	}
	s.firstPlacing(copied.GetId())
	placed, err := s.sites.Branch(ctx, siteOf(source), requestOf(copied))
	if err != nil {
		s.log.Warn().Str("session_id", copied.GetId()).Str("code", codeOf(err, CodeWorksiteDeclined)).
			Msg("branch the worksite of the session")
		return copied
	}
	notice := noticeOf(placed)
	if notice == nil && placed.Site.Provider != "" && !placed.Site.FromSource {
		notice = &hubloov1.Notice{
			Kind: hubloov1.NoticeKind_NOTICE_KIND_WORKSITE_FROM_ORIGIN, Code: CodeWorksiteFromOrigin,
			Text: "This copy starts from the branch of its source as the origin has it: what the source did not push is not in it.",
		}
	}
	if err := s.keepSite(ctx, userID, copied, worksiteOf(placed.Site), notice); err != nil {
		s.log.Error().Err(err).Str("session_id", copied.GetId()).Msg("keep the worksite of the session")
	}
	return copied
}

// releaseBehind lets the worksite of an archived session go behind the answer of the archive,
// unless the session left the archive meanwhile. What the provider kept, work not pushed or not
// committed, the session keeps saying, and the inspector follows the archived session to show it
// and offer to discard it.
func (s *service) releaseBehind(userID, sessionID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closing {
		return
	}
	s.behind.Go(func() {
		ctx, cancel := context.WithTimeout(s.backgroundCtx, releaseTimeout)
		defer cancel()
		// No agent starts in the worksite while it is let go.
		unlock := s.starting.lock(sessionID)
		defer unlock()
		sess, err := s.sessions.Get(ctx, userID, sessionID)
		if err != nil || !sess.GetArchived() || sess.GetWorksite() == nil || sess.GetWorksite().GetReleased() {
			return
		}
		if s.shared(ctx, userID, sess) {
			// The session leaves it to the others.
			if _, err := s.change(ctx, userID, sessionID, "", func(current *hubloov1.Session) bool {
				if current.GetWorksite() == nil {
					return false
				}
				current.Worksite.Released = true
				return true
			}); err != nil {
				s.log.Warn().Err(err).Str("session_id", sessionID).Msg("leave the worksite of an archived session to the others")
			}
			return
		}
		err = s.releaseSite(ctx, userID, sess, false)
		switch {
		case errors.Is(err, worksite.ErrUnpushedWork), errors.Is(err, worksite.ErrUncommittedWork):
			s.log.Info().Str("session_id", sessionID).Str("code", codeOf(err, "")).
				Msg("the worksite of an archived session keeps work its provider would lose")
			// The archived session shows what its worksite kept, and offers to discard it.
			if kept, getErr := s.sessions.Get(ctx, userID, sessionID); getErr == nil {
				s.follow(ctx, userID, kept)
			}
		case err != nil:
			s.log.Warn().Str("session_id", sessionID).Str("code", codeOf(err, "RELEASE_FAILED")).
				Msg("let the worksite of an archived session go")
		}
	})
}

// discardWorksite lets the worksite a session kept go with the work it holds, as its user asked
// from the inspector, the lock of the session held so that no agent starts in it meanwhile. The
// inspector is told, and stops following an archived session, which it followed only for it.
func (s *service) discardWorksite(ctx context.Context, userID, sessionID string) error {
	unlock := s.starting.lock(sessionID)
	defer unlock()
	sess, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	if w := sess.GetWorksite(); w == nil || w.GetReleased() {
		// Let go already: there is nothing left to discard.
		return nil
	}
	if !keptSite(sess) {
		return fmt.Errorf("%w: the worksite of the session keeps no work: it is in use", ErrInvalidArgument)
	}
	if err := s.releaseSite(ctx, userID, sess, true); err != nil {
		// The text of the provider may name a folder, or an origin with its credentials.
		return fmt.Errorf("%w: %s", ErrWorksiteNotReleased, codeOf(err, "RELEASE_FAILED"))
	}
	released, err := s.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return err //nolint:wrapcheck // the error of the repository
	}
	s.follow(ctx, userID, released)
	if released.GetArchived() {
		s.inspector.Unfollow(sessionID)
	}
	return nil
}

// releaseSite lets the worksite of a session go, discarding what it holds when discard, and
// records on the session what became of it: let go, or kept for the work it holds.
func (s *service) releaseSite(ctx context.Context, userID string, sess *hubloov1.Session, discard bool) error {
	released, err := s.sites.Release(ctx, siteOf(sess), discard)
	kept := ""
	switch {
	case errors.Is(err, worksite.ErrUnpushedWork):
		kept = worksite.ErrUnpushedWork.Error()
	case errors.Is(err, worksite.ErrUncommittedWork):
		kept = worksite.ErrUncommittedWork.Error()
	case err != nil:
		return fmt.Errorf("release the worksite: %w", err)
	}
	_, changeErr := s.change(ctx, userID, sess.GetId(), "", func(current *hubloov1.Session) bool {
		w := current.GetWorksite()
		if w == nil {
			return false
		}
		before := proto.CloneOf(w)
		w.Branch, w.Kept, w.Released = released.Branch, kept, kept == ""
		return !proto.Equal(before, w)
	})
	if changeErr != nil {
		return fmt.Errorf("record what became of the worksite: %w", changeErr)
	}
	return err
}
