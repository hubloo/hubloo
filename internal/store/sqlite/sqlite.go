// Package sqlite runs the units of work of the service in transactions of its SQLite database.
package sqlite

import (
	"context"
	"database/sql"
	"fmt"
	"runtime"
	"strings"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/card"
	cardsqlite "github.com/hubloo/hubloo/internal/card/sqlite"
	"github.com/hubloo/hubloo/internal/command"
	commandsqlite "github.com/hubloo/hubloo/internal/command/sqlite"
	"github.com/hubloo/hubloo/internal/event"
	eventsqlite "github.com/hubloo/hubloo/internal/event/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
	historysqlite "github.com/hubloo/hubloo/internal/history/sqlite"
	"github.com/hubloo/hubloo/internal/item"
	itemsqlite "github.com/hubloo/hubloo/internal/item/sqlite"
	"github.com/hubloo/hubloo/internal/session"
	sessionsqlite "github.com/hubloo/hubloo/internal/session/sqlite"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/task"
	tasksqlite "github.com/hubloo/hubloo/internal/task/sqlite"
	"github.com/hubloo/hubloo/internal/taskrun"
	taskrunsqlite "github.com/hubloo/hubloo/internal/taskrun/sqlite"
)

// Module provides the Store of the database.
var Module = fx.Module("store.sqlite", fx.Provide(New))

// slowUnit is how long a unit of work that writes may hold the write lock, or wait for it, before
// it is logged: every other write waits for it, and one that waits past the busy timeout fails.
var slowUnit = time.Second

type transactions struct {
	db  *sql.DB
	log zerolog.Logger
}

// New returns the Store whose units of work are transactions of db. It logs to log the units of
// work that hold the writes back.
func New(db *sql.DB, log zerolog.Logger) store.Store {
	return &transactions{db: db, log: log}
}

// WithTx rolls the transaction back when fn fails or panics, the deferred rollback running before
// the panic goes on, and then puts back what the repositories set in the records of fn.
func (s *transactions) WithTx(ctx context.Context, fn func(ctx context.Context, tx store.Tx) error) error {
	return s.run(ctx, nil, fn)
}

// Read begins a deferred transaction, which takes no lock until it reads, and holds it read-only.
func (s *transactions) Read(ctx context.Context, fn func(ctx context.Context, tx store.Tx) error) error {
	return s.run(ctx, &sql.TxOptions{ReadOnly: true}, fn)
}

// run runs fn in a transaction begun with opts.
func (s *transactions) run(ctx context.Context, opts *sql.TxOptions, fn func(ctx context.Context, tx store.Tx) error) error {
	if store.InTx(ctx) {
		return store.ErrNested
	}
	asked := time.Now()
	tx, err := s.db.BeginTx(ctx, opts)
	if err != nil {
		// A unit of work that waited in vain is the write lost: the log names it with its wait.
		s.measure(opts, time.Since(asked), 0, err)
		return fmt.Errorf("begin a unit of work: %w", err)
	}
	begun := time.Now()
	// Deferred first, so that it runs last and counts the rollback of a unit of work undone.
	defer func() { s.measure(opts, begun.Sub(asked), time.Since(begun), nil) }()
	u := &unit{
		sessions:   sessionsqlite.NewTx(tx),
		items:      itemsqlite.NewTx(tx),
		events:     eventsqlite.NewTx(tx),
		cursors:    sessionsqlite.NewReadCursorsTx(tx),
		commands:   commandsqlite.NewTx(tx),
		imports:    historysqlite.NewTx(tx),
		cards:      cardsqlite.NewTx(tx),
		tasks:      tasksqlite.New(tx),
		executions: taskrunsqlite.New(tx),
	}
	committed := false
	defer func() {
		if !committed {
			_ = tx.Rollback()
			u.restore()
		}
	}()
	if err := fn(store.ContextInTx(ctx), u); err != nil {
		return err
	}
	if err := tx.Commit(); err != nil {
		return fmt.Errorf("commit a unit of work: %w", err)
	}
	committed = true
	return nil
}

// measure logs a unit of work that writes and held the write lock past slowUnit, which held the
// other writes back, or waited for it past slowUnit, held back by another one; a unit of work that
// only reads takes no lock. It names the functions that ran the unit of work, which the log alone
// would not tell apart.
func (s *transactions) measure(opts *sql.TxOptions, waited, held time.Duration, failed error) {
	if opts != nil && opts.ReadOnly || waited < slowUnit && held < slowUnit {
		return
	}
	s.log.Warn().Err(failed).Str("unit", caller()).Dur("held", held).Dur("waited", waited).Msg("slow unit of work")
}

// callerFrames is how many functions caller names, from the one that asked for the unit of work.
const callerFrames = 4

// caller returns the functions that asked for the running unit of work, innermost first, outside
// this package and the runtime, with the path of the module left out.
func caller() string {
	pcs := make([]uintptr, 32)
	frames := runtime.CallersFrames(pcs[:runtime.Callers(2, pcs)])
	var names []string
	for len(names) < callerFrames {
		frame, more := frames.Next()
		name := frame.Function
		if !strings.HasPrefix(name, thisPackage) && !strings.HasPrefix(name, "runtime.") && name != "" {
			names = append(names, strings.TrimPrefix(name, modulePath))
		}
		if !more {
			break
		}
	}
	return strings.Join(names, " < ")
}

const (
	// modulePath prefixes the name of every function of the service.
	modulePath = "github.com/hubloo/hubloo/"
	// thisPackage prefixes the functions of this package, which ask for no unit of work of their own.
	thisPackage = modulePath + "internal/store/sqlite."
)

// unit gives the repositories of a transaction and remembers, for each write, how to put back what
// the write set in the record of the caller.
type unit struct {
	sessions   session.SessionRepository
	items      item.ItemRepository
	events     event.EventLog
	cursors    session.ReadCursorRepository
	commands   command.CommandLog
	imports    history.ImportRepository
	cards      card.Repository
	tasks      task.Repository
	executions taskrun.Repository
	undo       []func()
}

func (u *unit) Sessions() session.SessionRepository { return &sessions{u.sessions, u} }

func (u *unit) Items() item.ItemRepository { return &items{u.items, u} }

func (u *unit) Events() event.EventLog { return &events{u.events, u} }

// ReadCursors and Commands set nothing in the records of the caller: nothing to put back.
func (u *unit) ReadCursors() session.ReadCursorRepository { return u.cursors }

func (u *unit) Commands() command.CommandLog { return u.commands }

// Imports returns the repository as it is: it sets nothing in the states it is given.
func (u *unit) Imports() history.ImportRepository { return u.imports }

// Cards returns the repository as it is: it sets nothing in the records it is given.
func (u *unit) Cards() card.Repository { return u.cards }

// Tasks returns the repository as it is: it sets nothing in the records it is given.
func (u *unit) Tasks() task.Repository { return u.tasks }

// Executions returns the repository as it is: the identifier it sets in a record of a unit of work
// undone names nothing, and its next creation sets another.
func (u *unit) Executions() taskrun.Repository { return u.executions }

// restore undoes the changes to the records, the last one first.
func (u *unit) restore() {
	for i := len(u.undo) - 1; i >= 0; i-- {
		u.undo[i]()
	}
}

type sessions struct {
	session.SessionRepository
	unit *unit
}

func (r *sessions) Create(ctx context.Context, userID string, s *hubloov1.Session) error {
	id, created, updated, settings := s.GetId(), s.GetCreateTime(), s.GetUpdateTime(), s.GetSettings()
	r.unit.undo = append(r.unit.undo, func() {
		s.Id, s.CreateTime, s.UpdateTime, s.Settings = id, created, updated, settings
	})
	return r.SessionRepository.Create(ctx, userID, s) //nolint:wrapcheck // the error of the repository
}

func (r *sessions) Update(ctx context.Context, userID string, s *hubloov1.Session) error {
	updated := s.GetUpdateTime()
	r.unit.undo = append(r.unit.undo, func() { s.UpdateTime = updated })
	return r.SessionRepository.Update(ctx, userID, s) //nolint:wrapcheck // the error of the repository
}

type items struct {
	item.ItemRepository
	unit *unit
}

func (r *items) Upsert(ctx context.Context, userID string, it *hubloov1.Item) error {
	id, position, created := it.GetId(), it.GetPosition(), it.GetCreateTime()
	r.unit.undo = append(r.unit.undo, func() { it.Id, it.Position, it.CreateTime = id, position, created })
	return r.ItemRepository.Upsert(ctx, userID, it) //nolint:wrapcheck // the error of the repository
}

type events struct {
	event.EventLog
	unit *unit
}

func (r *events) Append(ctx context.Context, userID string, e *hubloov1.Event) (int64, error) {
	seq, at := e.GetSeq(), e.GetTime()
	r.unit.undo = append(r.unit.undo, func() { e.Seq, e.Time = seq, at })
	return r.EventLog.Append(ctx, userID, e) //nolint:wrapcheck // the error of the repository
}
