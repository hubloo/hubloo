package sessionservice

import (
	"context"
	"time"

	"github.com/hubloo/hubloo/internal/card"
)

// RefreshMenusAfterAMiss asks for the menus of a session as a request that found none kept and no
// agent running does, and waits for them.
func RefreshMenusAfterAMiss(ctx context.Context, s SessionService, userID, sessionID string) error {
	svc := s.(*service)
	sess, err := svc.sessions.Get(ctx, userID, sessionID)
	if err != nil {
		return err
	}
	key, _ := svc.menuKey(ctx, userID, menuModels, sess)
	return (<-svc.refreshMenus(userID, sess, key, nil, true)).Err
}

// WaitResumed waits until the background work of Resume has ended.
func WaitResumed(s SessionService) {
	s.(*service).background.Wait()
}

// SetResumeTimeouts bounds the following and the recovery of each session Resume finds.
func SetResumeTimeouts(s SessionService, follow, recover time.Duration) {
	svc := s.(*service)
	svc.followTimeout, svc.recoverTimeout = follow, recover
}

// SetClock replaces the clock of the service.
func SetClock(s SessionService, now func() time.Time) {
	s.(*service).now = now
}

// MenuStaleAfter is how long the menus kept are served without being refreshed.
const MenuStaleAfter = menuStaleAfter

// WaitBehind waits until the work left behind the answers of the requests has ended: the starts of
// the agents of new sessions, and the stops of those of deleted ones.
func WaitBehind(s SessionService) {
	s.(*service).behind.Wait()
}

// SetSessionAssetBytes bounds the bytes the assets of a session hold together, for the sites c
// gives from then on.
func SetSessionAssetBytes(c card.Cards, n int64) {
	c.(*cards).sessionAssetBytes = n
}
