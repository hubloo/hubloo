// Package menu keeps the menus the agents gave, such as their models and their slash commands, so
// that a menu opens at once, even after the service starts again.
package menu

import (
	"context"
	"errors"
	"time"
)

// ErrNotFound is returned for a menu that was never kept.
var ErrNotFound = errors.New("MENU_NOT_FOUND")

// Menu is a menu an agent gave.
type Menu struct {
	// Key names what the menu depends on, such as the agent, its folder and its settings; the
	// repository only compares it.
	Key string
	// Data is the menu as the caller encoded it.
	Data []byte
	// RefreshedAt is when an agent last gave the menu.
	RefreshedAt time.Time
}

// MenuRepository keeps a menu per user and key. Every call is scoped to a user: the menus of
// another user are never seen.
type MenuRepository interface {
	// Get returns the menu of the user kept under key, or ErrNotFound.
	Get(ctx context.Context, userID, key string) (Menu, error)
	// Put keeps a menu of the user under its key, in place of the one kept there. It fails with
	// user.ErrNotFound for an unknown user.
	Put(ctx context.Context, userID string, menu Menu) error
	// Prune forgets the menus of the user last refreshed before a time, whose agent, folder or
	// settings have likely gone, and returns how many it forgot.
	Prune(ctx context.Context, userID string, before time.Time) (int64, error)
}
