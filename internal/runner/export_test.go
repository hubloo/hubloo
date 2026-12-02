package runner

import "slices"

// Recorded returns the pids the lineage of the runner p records, sorted.
func Recorded(p Process) []int {
	l := p.(*process).lineage
	l.mu.Lock()
	defer l.mu.Unlock()
	pids := make([]int, 0, len(l.known))
	for pid := range l.known {
		pids = append(pids, pid)
	}
	slices.Sort(pids)
	return pids
}
