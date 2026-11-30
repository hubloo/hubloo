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
