// Package sqlite stores the projects in the SQLite database of the service, outside the units of
// work: a project is found or created on its own.
package sqlite

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"go.uber.org/fx"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	database "github.com/hubloo/hubloo/internal/database/sqlite"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/project"
	"github.com/hubloo/hubloo/internal/store"
	"github.com/hubloo/hubloo/internal/user"
	"github.com/hubloo/hubloo/pkg/kit/id"
)

// Module provides the ProjectRepository of the database.
var Module = fx.Module("project.sqlite", fx.Provide(New))

const columns = "id, name, remote, folder, created_at, updated_at"

// identity matches the project of a remote or, without one, of a folder: the two partial unique
// indexes of the table.
const identity = "user_id = ? AND remote = ? AND (remote <> '' OR folder = ?)"

type repository struct {
	conn database.Conn
}

// New returns the ProjectRepository stored in db.
func New(db *sql.DB) project.ProjectRepository {
	return &repository{conn: db}
}

func (r *repository) Ensure(ctx context.Context, userID string, p *hubloov1.Project) (bool, error) {
	if err := r.outside(ctx); err != nil {
		return false, err
	}
	if p.GetId() != "" {
		return false, project.ErrIDGiven
	}
	if p.GetRemote() == "" && p.GetFolder() == "" {
		return false, project.ErrNoIdentity
	}
	var (
		stored  *hubloov1.Project
		changed bool
	)
	err := database.InTx(ctx, r.conn, func(tx database.Conn) error {
		found, err := scan(tx.QueryRowContext(ctx, "SELECT "+columns+" FROM projects WHERE "+identity,
			userID, p.GetRemote(), p.GetFolder()).Scan)
		switch {
		case errors.Is(err, project.ErrNotFound):
			stored, err = create(ctx, tx, userID, p)
			changed = true
		case err == nil && found.GetRemote() != "" && project.Recased(found.GetName(), p.GetName()):
			stored, changed = found, true
			stored.Name = p.GetName()
			if _, err = tx.ExecContext(ctx, "UPDATE projects SET name = ? WHERE id = ?", stored.GetName(), stored.GetId()); err != nil {
				err = fmt.Errorf("rename a project: %w", err)
			}
		default:
			stored = found
		}
		return err
	})
	if err != nil {
		return false, err
	}
	// The record is set once stored, so that p can be given again after a failure.
	proto.Reset(p)
	proto.Merge(p, stored)
	return changed, nil
}

func create(ctx context.Context, tx database.Conn, userID string, p *hubloov1.Project) (*hubloov1.Project, error) {
	projectID, err := id.New("prj")
	if err != nil {
		return nil, err //nolint:wrapcheck // already says what failed
	}
	created := orNow(p.GetCreateTime())
	updated := p.GetUpdateTime()
	if updated == nil {
		updated = created
	}
	_, err = tx.ExecContext(ctx, "INSERT INTO projects (user_id, "+columns+") VALUES (?, ?, ?, ?, ?, ?, ?)",
		userID, projectID, p.GetName(), p.GetRemote(), p.GetFolder(), created.AsTime().UnixNano(), updated.AsTime().UnixNano())
	if database.IsForeignKeyViolation(err) {
		return nil, fmt.Errorf("user %s: %w", userID, user.ErrNotFound)
	}
	if err != nil {
		return nil, fmt.Errorf("create a project: %w", err)
	}
	return &hubloov1.Project{
		Id: projectID, Name: p.GetName(), Remote: p.GetRemote(), Folder: p.GetFolder(), CreateTime: created, UpdateTime: updated,
	}, nil
}

func (r *repository) Get(ctx context.Context, userID, projectID string) (*hubloov1.Project, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	return scan(r.conn.QueryRowContext(ctx,
		"SELECT "+columns+" FROM projects WHERE id = ? AND user_id = ?", projectID, userID).Scan)
}

func (r *repository) List(ctx context.Context, userID string) ([]*hubloov1.Project, error) {
	if err := r.outside(ctx); err != nil {
		return nil, err
	}
	rows, err := r.conn.QueryContext(ctx,
		"SELECT "+columns+" FROM projects WHERE user_id = ? ORDER BY updated_at DESC, id DESC", userID)
	if err != nil {
		return nil, fmt.Errorf("list the projects: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var projects []*hubloov1.Project
	for rows.Next() {
		p, err := scan(rows.Scan)
		if err != nil {
			return nil, err
		}
		projects = append(projects, p)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list the projects: %w", err)
	}
	return projects, nil
}

// outside refuses, with store.ErrNested, the ctx of a unit of work: the statements of the
// repository would wait for its transaction, which waits for them.
func (r *repository) outside(ctx context.Context) error {
	return store.Outside(ctx)
}

func orNow(t *timestamppb.Timestamp) *timestamppb.Timestamp {
	if t == nil {
		return timestamppb.New(time.Now())
	}
	return t
}

// scan reads a row through the Scan of a *sql.Row or a *sql.Rows.
func scan(row func(dest ...any) error) (*hubloov1.Project, error) {
	var (
		p                hubloov1.Project
		created, changed int64
	)
	err := row(&p.Id, &p.Name, &p.Remote, &p.Folder, &created, &changed)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, project.ErrNotFound
	}
	if err != nil {
		return nil, fmt.Errorf("read a project: %w", err)
	}
	p.CreateTime = timestamppb.New(time.Unix(0, created))
	p.UpdateTime = timestamppb.New(time.Unix(0, changed))
	return &p, nil
}
