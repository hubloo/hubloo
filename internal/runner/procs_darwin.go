package runner

import (
	"fmt"

	"golang.org/x/sys/unix"
)

// zombie is the state of a process that ended and waits for its parent to read how.
const zombie = 5

// startOf returns when the process pid started, in the unit of the table; zero when it cannot be
// read.
func startOf(pid int) int64 {
	k, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
	if err != nil || int(k.Proc.P_pid) != pid {
		return 0
	}
	return startTime(k)
}

// startTime is when a process started, in microseconds since the epoch.
func startTime(k *unix.KinfoProc) int64 {
	start := k.Proc.P_starttime
	return start.Sec*1_000_000 + int64(start.Usec)
}

// processes lists the processes of the system that still run, by pid.
func processes() (map[int]proc, error) {
	all, err := unix.SysctlKinfoProcSlice("kern.proc.all")
	if err != nil {
		return nil, fmt.Errorf("list the processes: %w", err)
	}
	table := make(map[int]proc, len(all))
	for _, k := range all {
		if k.Proc.P_stat == zombie {
			continue
		}
		p := proc{
			pid: int(k.Proc.P_pid), ppid: int(k.Eproc.Ppid), pgid: int(k.Eproc.Pgid), start: startTime(&k),
		}
		table[p.pid] = p
	}
	return table, nil
}
