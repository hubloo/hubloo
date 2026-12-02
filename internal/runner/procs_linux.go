package runner

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
)

// startOf returns when the process pid started, in the unit of the table; zero when it cannot be
// read.
func startOf(pid int) int64 {
	stat, err := os.ReadFile(filepath.Join("/proc", strconv.Itoa(pid), "stat"))
	if err != nil {
		return 0
	}
	p, ok := parseStat(stat)
	if !ok {
		return 0
	}
	return p.start
}

// processes lists the processes of the system that still run, by pid, from /proc.
func processes() (map[int]proc, error) {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil, fmt.Errorf("list the processes: %w", err)
	}
	table := make(map[int]proc, len(entries))
	for _, entry := range entries {
		if _, err := strconv.Atoi(entry.Name()); err != nil {
			continue
		}
		stat, err := os.ReadFile(filepath.Join("/proc", entry.Name(), "stat"))
		if err != nil {
			continue
		}
		if p, ok := parseStat(stat); ok {
			table[p.pid] = p
		}
	}
	return table, nil
}

// parseStat reads a process from its /proc/<pid>/stat: its pid, its name between parentheses, which
// may hold anything, then fields from the state on, of which the parent is the second, the group
// the third and the start the twentieth. A process that ended and waits for its parent, a zombie,
// is not read.
func parseStat(stat []byte) (proc, bool) {
	open, end := bytes.IndexByte(stat, '('), bytes.LastIndexByte(stat, ')')
	if open < 0 || end < open {
		return proc{}, false
	}
	pid, err := strconv.Atoi(string(bytes.TrimSpace(stat[:open])))
	if err != nil {
		return proc{}, false
	}
	fields := bytes.Fields(stat[end+1:])
	if len(fields) < 20 || string(fields[0]) == "Z" {
		return proc{}, false
	}
	ppid, errP := strconv.Atoi(string(fields[1]))
	pgid, errG := strconv.Atoi(string(fields[2]))
	start, errS := strconv.ParseInt(string(fields[19]), 10, 64)
	if errP != nil || errG != nil || errS != nil {
		return proc{}, false
	}
	return proc{pid: pid, ppid: ppid, pgid: pgid, start: start}, true
}
