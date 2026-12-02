package runner

import (
	"sync"
	"syscall"
	"time"
)

// proc is a process as the table of the system lists it.
type proc struct {
	pid, ppid, pgid int
	// start tells apart two processes that took the same pid in turn.
	start int64
}

// lineage follows the processes a runner started, and those they started, even once they left its
// process group and lost their parent: Claude Code runs each command in a session of its own, which
// it stops as it exits but not when it is killed, and the command then belongs to launchd. Every
// process it records was in the group of the runner or a child of one it recorded, and is killed
// when the runner or its agent ends abnormally.
//
// Two narrow windows are accepted, as with the kill of a group by its id. A pid read in the table
// is checked by its start, but another process may take it between the read and the kill, since
// the pid of an ended process is free at once. A group a recorded process led is killed by its id,
// which no other process takes while the group has a member, but which may be taken in the same
// instant when the leader and its group end between the read and the kill.
type lineage struct {
	// root is the pid of the runner, which is the id of its group, and rootStart its start; zero
	// when it could not be read.
	root      int
	rootStart int64

	mu sync.Mutex
	// known holds the start of each process recorded, by pid.
	known map[int]int64
}

func newLineage(root int, rootStart int64) *lineage {
	return &lineage{root: root, rootStart: rootStart, known: map[int]int64{}}
}

// observe records the processes of table that descend from the runner: the members of its group,
// the children of a member or of a process recorded, and theirs. A process recorded that is gone,
// or whose pid another process took, is forgotten. The members of the group count only while the
// group is the runner's: its id is free once the group is empty, and a process that took the pid of
// the runner, which its start tells, may lead another group of that id.
func (l *lineage) observe(table map[int]proc) {
	l.mu.Lock()
	defer l.mu.Unlock()
	for pid, start := range l.known {
		if p, ok := table[pid]; !ok || p.start != start {
			delete(l.known, pid)
		}
	}
	runner, alive := table[l.root]
	ours := !alive || l.rootStart == 0 || runner.start == l.rootStart
	children := map[int][]int{}
	var queue []int
	for _, p := range table {
		children[p.ppid] = append(children[p.ppid], p.pid)
		if ours && p.pgid == l.root {
			queue = append(queue, p.pid)
		}
	}
	for pid := range l.known {
		queue = append(queue, pid)
	}
	seen := map[int]bool{}
	for len(queue) > 0 {
		pid := queue[0]
		queue = queue[1:]
		if seen[pid] {
			continue
		}
		seen[pid] = true
		l.known[pid] = table[pid].start
		queue = append(queue, children[pid]...)
	}
}

// kill kills every process recorded, with the group it leads; the runner itself is the business of
// its own group. It returns how many it killed.
func (l *lineage) kill(table map[int]proc) int {
	l.mu.Lock()
	defer l.mu.Unlock()
	killed := 0
	for pid, start := range l.known {
		p, ok := table[pid]
		if pid == l.root || !ok || p.start != start {
			continue
		}
		target := pid
		if p.pgid == pid {
			target = -pid
		}
		if syscall.Kill(target, syscall.SIGKILL) == nil {
			killed++
		}
	}
	return killed
}

// watch is the scan the runners of a launcher share: every interval while one lives, it lists the
// processes and has each runner record its own, so that the commands of an agent killed before its
// runner are known once its runner goes.
type watch struct {
	interval time.Duration

	mu       sync.Mutex
	lineages map[*lineage]bool
	// stop ends the scan under way; nil while none runs.
	stop chan struct{}
}

// add has the scan follow l, starting it when it was idle.
func (w *watch) add(l *lineage) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.lineages[l] = true
	if w.stop == nil {
		w.stop = make(chan struct{})
		go w.loop(w.stop)
	}
}

// remove stops following l, and ends the scan once it follows none.
func (w *watch) remove(l *lineage) {
	w.mu.Lock()
	defer w.mu.Unlock()
	delete(w.lineages, l)
	if len(w.lineages) == 0 && w.stop != nil {
		close(w.stop)
		w.stop = nil
	}
}

func (w *watch) loop(stop <-chan struct{}) {
	ticker := time.NewTicker(w.interval)
	defer ticker.Stop()
	for {
		select {
		case <-stop:
			return
		case <-ticker.C:
		}
		w.mu.Lock()
		lineages := make([]*lineage, 0, len(w.lineages))
		for l := range w.lineages {
			lineages = append(lineages, l)
		}
		w.mu.Unlock()
		table, err := processes()
		if err != nil {
			continue
		}
		for _, l := range lineages {
			l.observe(table)
		}
	}
}
