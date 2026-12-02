package runner

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"syscall"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// table lays processes out by pid.
func table(procs ...proc) map[int]proc {
	t := make(map[int]proc, len(procs))
	for _, p := range procs {
		t[p.pid] = p
	}
	return t
}

func TestALineageRecordsTheGroupOfTheRunnerAndWhatItStarted(t *testing.T) {
	l := newLineage(100, 1)

	l.observe(table(
		proc{pid: 100, ppid: 1, pgid: 100, start: 1},
		// The agent, in the group of the runner, and the command it runs in a session of its own.
		proc{pid: 101, ppid: 100, pgid: 100, start: 2},
		proc{pid: 200, ppid: 101, pgid: 200, start: 3},
		proc{pid: 201, ppid: 200, pgid: 200, start: 4},
		// The service and a process of someone else.
		proc{pid: 50, ppid: 1, pgid: 50, start: 0},
		proc{pid: 300, ppid: 1, pgid: 300, start: 5},
	))

	assert.Equal(t, map[int]int64{100: 1, 101: 2, 200: 3, 201: 4}, l.known)
}

func TestALineageLeavesTheGroupOfAProcessThatTookThePidOfTheRunner(t *testing.T) {
	l := newLineage(100, 1)

	l.observe(table(
		proc{pid: 100, ppid: 1, pgid: 100, start: 7},
		proc{pid: 101, ppid: 100, pgid: 100, start: 8},
	))

	assert.Empty(t, l.known)
}

func TestALineageKeepsTheGroupOfARunnerThatEnded(t *testing.T) {
	l := newLineage(100, 1)

	// The runner ended; its agent keeps the group, whose id nobody takes while it lives.
	l.observe(table(proc{pid: 101, ppid: 1, pgid: 100, start: 2}))

	assert.Equal(t, map[int]int64{101: 2}, l.known)
}

func TestALineageKeepsWhatLostItsParentAndForgetsWhatEnded(t *testing.T) {
	l := newLineage(100, 1)
	l.observe(table(
		proc{pid: 100, ppid: 1, pgid: 100, start: 1},
		proc{pid: 101, ppid: 100, pgid: 100, start: 2},
		proc{pid: 200, ppid: 101, pgid: 200, start: 3},
		proc{pid: 202, ppid: 101, pgid: 202, start: 4},
	))

	// The agent was killed: its command belongs to launchd and starts a child; another took the
	// pid of a command that ended.
	l.observe(table(
		proc{pid: 100, ppid: 1, pgid: 100, start: 1},
		proc{pid: 200, ppid: 1, pgid: 200, start: 3},
		proc{pid: 203, ppid: 200, pgid: 200, start: 6},
		proc{pid: 202, ppid: 1, pgid: 202, start: 9},
	))

	assert.Equal(t, map[int]int64{100: 1, 200: 3, 203: 6}, l.known)
}

func TestALineageKillsWhatItRecordedWithTheGroupItLeads(t *testing.T) {
	command := exec.CommandContext(context.Background(), "sh", "-c", "sleep 60 & wait")
	command.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	require.NoError(t, command.Start())
	exited := make(chan struct{})
	go func() { _ = command.Wait(); close(exited) }()
	t.Cleanup(func() { _ = syscall.Kill(-command.Process.Pid, syscall.SIGKILL) })
	procs, err := processes()
	require.NoError(t, err)
	pid := command.Process.Pid
	l := newLineage(os.Getpid(), 0)
	l.known[pid] = procs[pid].start
	// A pid the lineage recorded for a process that ended, now another's: never killed.
	l.known[os.Getpid()] = procs[os.Getpid()].start + 1

	killed := l.kill(procs)

	assert.Equal(t, 1, killed)
	select {
	case <-exited:
	case <-time.After(5 * time.Second):
		require.FailNow(t, "the command lives on")
	}
	assert.Eventually(t, func() bool {
		return errors.Is(syscall.Kill(-pid, 0), syscall.ESRCH)
	}, 5*time.Second, 20*time.Millisecond, "the group of the command goes with it")
}

func TestTheStartOfAProcessIsTheOneTheTableGives(t *testing.T) {
	procs, err := processes()
	require.NoError(t, err)

	assert.Equal(t, procs[os.Getpid()].start, startOf(os.Getpid()))
	assert.Zero(t, startOf(-1))
}

func TestTheProcessesOfTheSystemHoldThisOne(t *testing.T) {
	procs, err := processes()
	require.NoError(t, err)

	self, ok := procs[os.Getpid()]
	require.True(t, ok)
	assert.Equal(t, os.Getppid(), self.ppid)
	assert.Equal(t, syscall.Getpgrp(), self.pgid)
	assert.Positive(t, self.start)
	again, err := processes()
	require.NoError(t, err)
	assert.Equal(t, self.start, again[os.Getpid()].start)
}
