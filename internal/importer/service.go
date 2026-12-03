package importer

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/store"
)

// Module provides the Service, which follows the history from the start of the service to its
// stop whether anything asks for it or not, and the Claims it is.
var Module = fx.Module("importer",
	fx.Provide(NewService, func(s Service) Claims { return s }),
	fx.Invoke(func(Service) {}),
)

// catchUpSlack widens the catch-up back in time: the watcher looks at the history now and then,
// so what was written in its last moments before it stopped may have gone unseen.
const catchUpSlack = time.Minute

// DefaultLiveCheck is how often the sessions shown live are looked at again, to show them no
// longer live once their conversation stops growing.
const DefaultLiveCheck = 5 * time.Second

// Options tune the service; a zero field takes its default.
type Options struct {
	// LiveCheck is how often the sessions shown live are looked at again.
	LiveCheck time.Duration
	// Every returns a channel ticking every d and the function that stops it; a time.Ticker by
	// default.
	Every func(d time.Duration) (<-chan time.Time, func())
	// Now is the clock, time.Now by default.
	Now func() time.Time
}

func (o Options) withDefaults() Options {
	if o.LiveCheck <= 0 {
		o.LiveCheck = DefaultLiveCheck
	}
	if o.Every == nil {
		o.Every = func(d time.Duration) (<-chan time.Time, func()) {
			ticker := time.NewTicker(d)
			return ticker.C, ticker.Stop
		}
	}
	if o.Now == nil {
		o.Now = time.Now
	}
	return o
}

// Deps are what the service works with.
type Deps struct {
	fx.In

	Lifecycle fx.Lifecycle
	Importer  history.Importer
	Watcher   history.Watcher
	Settings  SettingsRepository
	Imports   history.ImportRepository
	// Sink releases what the import made of a conversation another user claimed.
	Sink    history.Sink
	Store   store.Store
	Publish history.Publisher
	// Live holds the conversations whose imported session was shown live, by whatever import
	// brought them in: the service shows them no longer live once they stop growing.
	Live *history.LiveSet
	// DefaultUser is the user the history of the machine belongs to: the account the service runs
	// under keeps it.
	DefaultUser identity.DefaultUserID
	Log         zerolog.Logger
}

type service struct {
	deps Deps
	opts Options
	log  zerolog.Logger

	ctx    context.Context //nolint:containedctx // the lifetime of the service, cancelled when it stops
	cancel context.CancelFunc

	// settingsMu serialises the changes of the settings.
	settingsMu sync.Mutex

	mu      sync.Mutex
	closed  bool
	running sync.WaitGroup
	jobs    map[string]history.Job
	// catchUps holds the catch-up running for each user.
	catchUps map[string]*catchUp
	// unsettled holds, for each conversation whose change is being imported or failed to be, when
	// the change came: the history is known up to date only until the oldest of them.
	unsettled map[unsettledKey]time.Time
}

// unsettledKey is a conversation of a user.
type unsettledKey struct{ userID, id string }

// catchUp is a catch-up running in the background.
type catchUp struct {
	cancel context.CancelFunc
}

// NewService returns the Service, started and stopped with the service.
func NewService(deps Deps) Service {
	return NewServiceWithOptions(deps, Options{})
}

// NewServiceWithOptions is NewService tuned by opts.
func NewServiceWithOptions(deps Deps, opts Options) Service {
	ctx, cancel := context.WithCancel(context.Background())
	s := &service{
		deps: deps, opts: opts.withDefaults(), log: deps.Log, ctx: ctx, cancel: cancel,
		jobs: map[string]history.Job{}, catchUps: map[string]*catchUp{},
		unsettled: map[unsettledKey]time.Time{},
	}
	deps.Lifecycle.Append(fx.Hook{OnStart: s.start, OnStop: s.stop})
	return s
}

func (s *service) start(context.Context) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.running.Add(1)
	go s.run(s.ctx)
	return nil
}

// stop records how far the following knew the history, cancels the jobs, the catch-ups and the
// following of the history, and waits for them until ctx is done. An import it cuts short holds
// the record back to when its change came.
func (s *service) stop(ctx context.Context) error {
	s.followed(ctx)
	s.mu.Lock()
	s.closed = true
	for _, job := range s.jobs {
		job.Cancel()
	}
	for _, c := range s.catchUps {
		c.cancel()
	}
	s.mu.Unlock()
	s.cancel()
	ended := make(chan struct{})
	go func() {
		s.running.Wait()
		close(ended)
	}()
	select {
	case <-ended:
		return nil
	case <-ctx.Done():
		return fmt.Errorf("wait for the imports: %w", ctx.Err())
	}
}

// run resumes the import of the existing conversations an earlier run left unfinished, catches up
// on the conversations written while the service was stopped, then follows the history until the
// service stops.
func (s *service) run(ctx context.Context) {
	defer s.running.Done()
	s.resume(ctx)
	changes, err := s.deps.Watcher.Watch(ctx)
	if err != nil {
		s.log.Warn().Err(err).Msg("follow the history")
		return
	}
	tick, stop := s.opts.Every(s.opts.LiveCheck)
	defer stop()
	for {
		select {
		case <-ctx.Done():
			return
		case change, ok := <-changes:
			if !ok {
				return
			}
			s.follow(ctx, change)
		case <-tick:
			s.settle(ctx)
		}
	}
}

// resume starts the import of the existing conversations an earlier run left unfinished, unless
// the user asked for them since the service started: that import already went through them. It
// catches up on the conversations written since the following last knew the history.
func (s *service) resume(ctx context.Context) {
	s.settingsMu.Lock()
	defer s.settingsMu.Unlock()
	userID, settings, err := s.owner(ctx)
	if err != nil {
		s.log.Warn().Err(err).Msg("resume the import of the history")
		return
	}
	s.mu.Lock()
	_, asked := s.jobs[userID]
	s.mu.Unlock()
	if !asked && settings.ImportExisting && settings.ExistingImportedAt.IsZero() {
		s.startJob(ctx, userID)
	}
	if settings.AutoImport {
		s.catchUp(userID, settings.FollowedAt)
	}
}

// catchUp imports in the background the conversations of the user written since the following
// last knew the history, then records that it knows it up to date. A following that never knew
// the history has nothing to catch up on: what was written before it is the existing
// conversations, which the user asks for apart.
func (s *service) catchUp(userID string, followedAt time.Time) {
	if followedAt.IsZero() {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || s.catchUps[userID] != nil {
		return
	}
	ctx, cancel := context.WithCancel(s.ctx)
	c := &catchUp{cancel: cancel}
	s.catchUps[userID] = c
	s.running.Add(1)
	go func() {
		defer s.running.Done()
		defer cancel()
		err := s.deps.Importer.CatchUp(ctx, userID, followedAt.Add(-catchUpSlack))
		s.mu.Lock()
		if s.catchUps[userID] == c {
			delete(s.catchUps, userID)
		}
		s.mu.Unlock()
		if err != nil {
			if ctx.Err() == nil {
				s.log.Warn().Err(err).Msg("catch up on the history")
			}
			return
		}
		s.followed(s.ctx)
	}()
}

// cancelCatchUp cancels the catch-up of the user, and tells whether one was running.
func (s *service) cancelCatchUp(userID string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, ok := s.catchUps[userID]
	if ok {
		c.cancel()
		delete(s.catchUps, userID)
	}
	return ok
}

// followed records that the following knows the history up to now, unless it is off or a
// catch-up still has to bring in what was written before.
func (s *service) followed(ctx context.Context) {
	s.settingsMu.Lock()
	defer s.settingsMu.Unlock()
	userID, settings, err := s.owner(ctx)
	if err == nil {
		s.mu.Lock()
		_, catching := s.catchUps[userID]
		s.mu.Unlock()
		if !settings.AutoImport || catching {
			return
		}
		settings.FollowedAt = s.upToDate(userID)
		err = s.deps.Settings.Put(ctx, userID, settings)
	}
	if err != nil && ctx.Err() == nil {
		s.log.Warn().Err(err).Msg("record how far the history was followed")
	}
}

// upToDate is until when the following knows the history of the user: now, unless the import of
// a change is under way or failed, which a catch-up from then on brings in.
func (s *service) upToDate(userID string) time.Time {
	at := s.opts.Now()
	s.mu.Lock()
	defer s.mu.Unlock()
	for key, since := range s.unsettled {
		if key.userID == userID && since.Before(at) {
			at = since
		}
	}
	return at
}

// owner returns the user the history belongs to and their settings.
func (s *service) owner(ctx context.Context) (string, Settings, error) {
	userID, err := s.deps.DefaultUser(ctx)
	if err != nil {
		return "", Settings{}, fmt.Errorf("find the owner of the history: %w", err)
	}
	settings, err := s.deps.Settings.Get(ctx, userID)
	if err != nil {
		return "", Settings{}, fmt.Errorf("read the settings: %w", err)
	}
	return userID, settings, nil
}

// follow imports a conversation that appeared or grew, when its owner follows the new ones; the
// import shows its session live while another process writes it.
func (s *service) follow(ctx context.Context, change history.Change) {
	userID, settings, err := s.owner(ctx)
	if err != nil {
		s.log.Warn().Err(err).Msg("follow the history")
		return
	}
	if !settings.AutoImport {
		return
	}
	key := unsettledKey{userID: userID, id: change.ConversationID}
	s.mu.Lock()
	if _, failed := s.unsettled[key]; !failed {
		s.unsettled[key] = s.opts.Now()
	}
	s.mu.Unlock()
	err = s.deps.Importer.Import(ctx, userID, change.ConversationID)
	// A conversation gone since leaves nothing to catch up on.
	settled := err == nil || errors.Is(err, history.ErrNotImported) || errors.Is(err, history.ErrConversationEmpty) ||
		errors.Is(err, history.ErrConversationNotFound)
	if settled {
		s.mu.Lock()
		delete(s.unsettled, key)
		s.mu.Unlock()
	}
	switch {
	case errors.Is(err, history.ErrNotImported), errors.Is(err, history.ErrConversationEmpty):
		// The service runs the session of the conversation itself, the user deleted it, or it has
		// no message yet: the conversation grows every few seconds while it runs, so this is no
		// news worth a line.
		return
	case err != nil:
		if ctx.Err() == nil {
			s.log.Warn().Err(err).Str("conversation", change.ConversationID).Msg("import a conversation")
		}
		return
	}
}

// settle shows no longer live the sessions shown live whose conversation stopped growing, whether
// the following, a catch-up or the import of the existing conversations brought them in.
func (s *service) settle(ctx context.Context) {
	for _, conv := range s.deps.Live.List() {
		if live, err := s.deps.Watcher.IsLive(ctx, history.Conversation{ID: conv.ID, Path: conv.Path}); err == nil && live {
			continue
		}
		s.deps.Live.Remove(conv)
		if err := s.announce(ctx, conv); err != nil && ctx.Err() == nil {
			s.log.Warn().Err(err).Str("conversation", conv.ID).Msg("show a session no longer live")
		}
	}
}

// announce journals the imported session of a conversation as it is, no longer live, and
// publishes it once kept.
func (s *service) announce(ctx context.Context, conv history.LiveConversation) error {
	var journal []*hubloov1.Event
	err := s.deps.Store.WithTx(ctx, func(ctx context.Context, tx store.Tx) error {
		journal = nil
		ses, err := tx.Sessions().GetByExecutorSessionID(ctx, conv.UserID, conv.ID)
		if errors.Is(err, session.ErrNotFound) {
			return nil
		}
		if err != nil {
			return fmt.Errorf("find the session: %w", err)
		}
		if !ses.GetImported() {
			return nil
		}
		// The user may have taken the session back since, giving it settings that hold keys.
		e := &hubloov1.Event{Change: &hubloov1.Event_Session{Session: session.Redact(ses)}}
		if _, err := tx.Events().Append(ctx, conv.UserID, e); err != nil {
			return fmt.Errorf("journal the session: %w", err)
		}
		journal = append(journal, e)
		return nil
	})
	if err != nil {
		return err //nolint:wrapcheck // says what failed already
	}
	if len(journal) > 0 {
		s.deps.Publish(conv.UserID, journal)
	}
	return nil
}

// startJob starts the import of the existing conversations of the user, unless one runs, and
// records when it goes through to the end.
func (s *service) startJob(ctx context.Context, userID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return
	}
	job := s.deps.Importer.Start(ctx, userID)
	if s.jobs[userID] == job {
		return
	}
	s.jobs[userID] = job
	s.running.Add(1)
	go s.await(userID, job)
}

func (s *service) await(userID string, job history.Job) {
	defer s.running.Done()
	<-job.Done()
	if err := job.Err(); err != nil {
		s.log.Info().Err(err).Msg("import of the history stopped early")
		return
	}
	s.settingsMu.Lock()
	defer s.settingsMu.Unlock()
	settings, err := s.deps.Settings.Get(s.ctx, userID)
	if err == nil && settings.ImportExisting {
		settings.ExistingImportedAt = s.opts.Now()
		err = s.deps.Settings.Put(s.ctx, userID, settings)
	}
	if err != nil {
		s.log.Warn().Err(err).Msg("record the import of the history")
	}
}

// owns refuses, with ErrNotOwner, another user than the one the history belongs to.
func (s *service) owns(ctx context.Context, userID string) error {
	owner, err := s.deps.DefaultUser(ctx)
	if err != nil {
		return fmt.Errorf("find the owner of the history: %w", err)
	}
	if userID != owner {
		return ErrNotOwner
	}
	return nil
}

func (s *service) Settings(ctx context.Context, userID string) (Settings, error) {
	if err := s.owns(ctx, userID); err != nil {
		return Settings{}, err
	}
	settings, err := s.deps.Settings.Get(ctx, userID)
	if err != nil {
		return Settings{}, fmt.Errorf("read the settings: %w", err)
	}
	return settings, nil
}

// UpdateSettings starts a pass over the existing conversations whenever they are asked for, even
// when they already were: it imports only what changed since the last one.
func (s *service) UpdateSettings(ctx context.Context, userID string, change SettingsChange) (Settings, error) {
	if err := s.owns(ctx, userID); err != nil {
		return Settings{}, err
	}
	s.settingsMu.Lock()
	defer s.settingsMu.Unlock()
	settings, err := s.deps.Settings.Get(ctx, userID)
	if err != nil {
		return Settings{}, fmt.Errorf("read the settings: %w", err)
	}
	following := settings.AutoImport
	if change.AutoImport != nil {
		settings.AutoImport = *change.AutoImport
	}
	switch {
	case following && !settings.AutoImport:
		// The conversations written from now on are caught up when the following resumes; a
		// catch-up cut short leaves the earlier mark, so that it is done again in full.
		if !s.cancelCatchUp(userID) {
			settings.FollowedAt = s.upToDate(userID)
		}
	case !following && settings.AutoImport && settings.FollowedAt.IsZero():
		settings.FollowedAt = s.opts.Now()
	}
	if change.ImportExisting != nil {
		settings.ImportExisting = *change.ImportExisting
		if settings.ImportExisting {
			settings.ExistingImportedAt = time.Time{}
		}
	}
	if err := s.deps.Settings.Put(ctx, userID, settings); err != nil {
		return Settings{}, fmt.Errorf("store the settings: %w", err)
	}
	if change.ImportExisting != nil {
		if *change.ImportExisting {
			s.startJob(ctx, userID)
		} else {
			s.cancelJob(userID)
		}
	}
	if !following && settings.AutoImport {
		s.catchUp(userID, settings.FollowedAt)
	}
	return settings, nil
}

func (s *service) cancelJob(userID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if job, ok := s.jobs[userID]; ok {
		job.Cancel()
	}
}

// Claimed releases synchronously, once the unit of work that recorded the conversation is kept: the
// command that recorded it answers once the import of the default user holds nothing of it. The
// release outlives the request.
func (s *service) Claimed(ctx context.Context, userID, conversationID string) {
	ctx = context.WithoutCancel(ctx)
	owner, err := s.deps.DefaultUser(ctx)
	if err != nil {
		s.log.Warn().Err(err).Msg("find the owner of the history to release a conversation")
		return
	}
	if userID == owner {
		return
	}
	if err := s.deps.Sink.Release(ctx, owner, conversationID); err != nil {
		s.log.Warn().Err(err).Str("conversation", conversationID).Msg("release a conversation another user claimed")
	}
}

func (s *service) Progress(userID string) (JobStatus, bool) {
	s.mu.Lock()
	job, ok := s.jobs[userID]
	s.mu.Unlock()
	if !ok {
		return JobStatus{}, false
	}
	status := JobStatus{Progress: job.Progress()}
	select {
	case <-job.Done():
		status.Err = job.Err()
	default:
		status.Running = true
	}
	return status, true
}

// MarkLive answers from the conversations the imports showed live, which the following looks at
// until they stop growing: a page of sessions reads neither the database nor the history for the
// others. The watcher tells about the file of each session shown live; a session the import
// released, or a conversation the watcher cannot tell about, is not live.
func (s *service) MarkLive(ctx context.Context, userID string, sessions ...*hubloov1.Session) error {
	shown := s.deps.Live.Sessions(userID)
	for _, ses := range sessions {
		if !ses.GetImported() {
			continue
		}
		if !shown[ses.GetId()] {
			ses.IsLive = false
			continue
		}
		state, err := s.deps.Imports.Get(ctx, userID, ses.GetId())
		if errors.Is(err, history.ErrImportNotFound) {
			ses.IsLive = false
			continue
		}
		if err != nil {
			return fmt.Errorf("find the import of %s: %w", ses.GetId(), err)
		}
		live, err := s.deps.Watcher.IsLive(ctx, history.Conversation{Path: state.Path})
		ses.IsLive = err == nil && live
	}
	return nil
}
