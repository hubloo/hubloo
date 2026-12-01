package sessionservice

import "time"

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
