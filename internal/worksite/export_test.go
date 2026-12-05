package worksite

import "time"

// NewSitesWaiting is NewSites waiting wait for the offer of each provider.
func NewSitesWaiting(folder Provider, providers []Provider, wait time.Duration) Sites {
	s := NewSites(folder, providers).(*sites)
	s.wait = wait
	return s
}
