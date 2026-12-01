package inspector

import (
	"context"
	"slices"

	"github.com/hubloo/hubloo/internal/executor"
)

// LimitRepository keeps the limits of the subscription the agents of each account of each user on
// this machine last reported: the limits belong to the account, not to a session, and the
// inspector shows them in every session of the account from the start, before its agent says
// anything. An account is named by the folder of the configuration of Claude Code it logs in
// from, empty for the default one; never by a secret. Every call is scoped to a user.
type LimitRepository interface {
	// Get returns the limits last put for the account of the user, in their order; none when none
	// were.
	Get(ctx context.Context, userID, account string) ([]executor.Limit, error)
	// Put replaces the limits of the account of the user; it fails with user.ErrNotFound for an
	// unknown user.
	Put(ctx context.Context, userID, account string, limits []executor.Limit) error
}

// accountKey names an account of a user.
type accountKey struct {
	userID, account string
}

// account is what the inspector knows of an account: the limits of its subscription, shared by
// all its sessions.
type account struct {
	limits []executor.Limit
	// known tells that an agent reported the limits, or that they were read back; loaded, that
	// the limits kept were read.
	known, loaded bool
}

// loadLimits reads the limits kept for the account of a session, once, unless an agent reported
// them first. A read that fails is tried again by the next session of the account followed.
func (i *inspector) loadLimits(ctx context.Context, f *followed) {
	if !f.subscribed {
		return
	}
	key := f.accountKey()
	i.mu.Lock()
	loaded := i.limits[key] != nil && i.limits[key].loaded
	i.mu.Unlock()
	if loaded {
		return
	}
	limits, err := i.limitRepo.Get(ctx, key.userID, key.account)
	if err != nil {
		i.log.Warn().Err(err).Msg("read the limits of the account")
		return
	}
	i.mu.Lock()
	defer i.mu.Unlock()
	a := i.account(key)
	if !a.known && len(limits) > 0 {
		a.limits, a.known = limits, true
	}
	a.loaded = true
}

// accountKey names the account of the session.
func (f *followed) accountKey() accountKey {
	return accountKey{userID: f.userID, account: f.account}
}

// account returns an account, made on first use; the caller holds mu.
func (i *inspector) account(key accountKey) *account {
	a := i.limits[key]
	if a == nil {
		a = &account{}
		i.limits[key] = a
	}
	return a
}

// limitsOf returns the limits of the account of a session, and whether they are known: a session
// without a subscription knows it has none.
func (i *inspector) limitsOf(f *followed) ([]executor.Limit, bool) {
	if !f.subscribed {
		return nil, true
	}
	return i.limitsOfAccount(f.accountKey())
}

func (i *inspector) limitsOfAccount(key accountKey) ([]executor.Limit, bool) {
	i.mu.Lock()
	defer i.mu.Unlock()
	a := i.limits[key]
	if a == nil {
		return nil, false
	}
	return slices.Clone(a.limits), a.known
}

// reportLimits records the limits the agent of a session reported for its account and keeps
// them, then runs the modules of the session and of the other sessions of the account the app
// shows. A session without a subscription shares nothing.
func (i *inspector) reportLimits(ctx context.Context, f *followed, limits []executor.Limit) {
	if !f.subscribed {
		return
	}
	key := f.accountKey()
	i.mu.Lock()
	a := i.account(key)
	a.limits, a.known = slices.Clone(limits), true
	shown := []*followed{f}
	for id := range i.viewed {
		if other := i.sessions[id]; other != nil && other != f && other.subscribed && other.accountKey() == key {
			shown = append(shown, other)
		}
	}
	i.mu.Unlock()
	i.keepLimits(ctx, key)
	for _, s := range shown {
		i.refresh(ctx, s, nil)
	}
}

// keepLimits writes the limits of an account as they stand now.
func (i *inspector) keepLimits(ctx context.Context, key accountKey) {
	i.putLimits.Lock()
	defer i.putLimits.Unlock()
	limits, _ := i.limitsOfAccount(key)
	if err := i.limitRepo.Put(ctx, key.userID, key.account, limits); err != nil {
		i.log.Warn().Err(err).Msg("keep the limits of the account")
	}
}
