package runner_test

// The fake runner stands in for hubloo-runner in the tests of the launcher: it speaks the same
// frames without an agent. The test binary is the fake runner when it runs as hubloo-runner (see
// TestMain), so that no other executable is built. The model of Start chooses how it behaves:
//
//   - "": answers Ready, echoes each Send as an AgentMessage, honours Stop;
//   - "stubborn": ignores Stop and the end of stdin;
//   - "deaf": stops reading its commands after Ready.
//
// The text of a Send triggers the rest: "crash" writes why to stderr and exits with status 3,
// "late crash" too but on the next command, "stderr" writes a few lines to stderr, "flood" two
// lines of 4096 bytes then a short one, "garbage" writes a frame that is no event, "spawn" starts a
// child and answers its pid, "spawn agent" starts a fake agent that runs a command in a session of
// its own, as Claude Code does, and answers both pids, "die" kills the fake runner as a crash would,
// "agent killed" says a signal killed the agent and exits, "env NAME" answers NAME=value from its
// environment.
//
// The fake agent is the test binary too, run by the fake runner with fakeAgentVariable set.

import (
	"bufio"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	"github.com/hubloo/hubloo/pkg/kit/frame"
)

// fakeAgentVariable makes the fake runner a fake agent.
const fakeAgentVariable = "FAKERUNNER_AGENT"

// fakeAgentMain is the main function of the fake agent: it starts a command in a session of its
// own, writes its pid, and waits.
func fakeAgentMain() {
	command := exec.CommandContext(context.Background(), "sleep", "60")
	command.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := command.Start(); err != nil {
		fakeFail(err.Error())
	}
	_, _ = os.Stdout.WriteString(strconv.Itoa(command.Process.Pid) + "\n")
	time.Sleep(time.Hour)
}

// fakeRunnerMain is the main function of the fake runner.
func fakeRunnerMain() {
	if os.Getenv(fakeAgentVariable) != "" {
		fakeAgentMain()
		return
	}
	if len(os.Args) > 1 && os.Args[1] == "--version" {
		_, _ = os.Stdout.WriteString("hubloo-runner 1.2.3 (claude code 2.1.300)\n")
		return
	}
	first := fakeRead()
	start := first.GetStart()
	if start == nil {
		fakeFail("the first command is not Start")
	}
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{RunnerVersion: "fake", ClaudeCodeVersion: "2.1.300"}}})
	startJSON, _ := protojson.Marshal(start)
	fakeMessage(string(startJSON))
	switch start.GetModel() {
	case "deaf":
		time.Sleep(time.Hour)
	case "stubborn":
		for {
			cmd := fakeReadOrNil()
			if cmd == nil {
				time.Sleep(time.Hour)
			}
			if cmd.GetSend() != nil {
				fakeHandle(cmd.GetSend().GetText())
			}
		}
	}
	for {
		cmd := fakeReadOrNil()
		if cmd == nil {
			return
		}
		switch {
		case cmd.GetStop() != nil:
			fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "stopped"}}})
		case cmd.GetSend() != nil:
			fakeHandle(cmd.GetSend().GetText())
		}
	}
}

func fakeHandle(text string) {
	switch text {
	case "crash":
		_, _ = os.Stderr.WriteString("fatal: out of luck\n")
		fakeExit(3)
	case "late crash":
		_, _ = os.Stderr.WriteString("fatal: out of luck\n")
		_ = fakeReadOrNil()
		fakeExit(3)
	case "stderr":
		_, _ = os.Stderr.WriteString("a warning\n" + strings.Repeat("x", 10_000) + "\nafter\n")
	case "flood":
		_, _ = os.Stderr.WriteString(strings.Repeat("x", 4096) + "\n" + strings.Repeat("y", 4096) + "\nshort\n")
	case "garbage":
		_ = frame.Write(os.Stdout, []byte{0xff, 0xff, 0xff})
	case "spawn":
		child := exec.CommandContext(context.Background(), "sleep", "60")
		if err := child.Start(); err != nil {
			fakeFail(err.Error())
		}
		fakeMessage(strconv.Itoa(child.Process.Pid))
	case "spawn agent":
		agent := exec.CommandContext(context.Background(), os.Args[0])
		agent.Env = append(os.Environ(), fakeAgentVariable+"=1")
		out, err := agent.StdoutPipe()
		if err != nil {
			fakeFail(err.Error())
		}
		if err := agent.Start(); err != nil {
			fakeFail(err.Error())
		}
		line, err := bufio.NewReader(out).ReadString('\n')
		if err != nil {
			fakeFail(err.Error())
		}
		// The fake runner reads how its agent ends, as the SDK does, so that a killed agent goes.
		go func() { _ = agent.Wait() }()
		fakeMessage(strconv.Itoa(agent.Process.Pid) + " " + strings.TrimSpace(line))
	case "agent killed":
		fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{
			Reason: "failed", AgentKilled: true,
		}}})
		fakeExit(0)
	case "die":
		_ = syscall.Kill(os.Getpid(), syscall.SIGKILL)
		time.Sleep(time.Hour)
	default:
		if name, ok := strings.CutPrefix(text, "env "); ok {
			fakeMessage(name + "=" + os.Getenv(name))
			return
		}
		fakeMessage(text)
	}
}

func fakeMessage(json string) {
	fakeEmit(&runnerv1.Event{Event: &runnerv1.Event_AgentMessage{AgentMessage: &runnerv1.AgentMessage{Json: json}}})
}

func fakeEmit(event *runnerv1.Event) {
	data, err := proto.Marshal(event)
	if err != nil {
		fakeFail(err.Error())
	}
	if err := frame.Write(os.Stdout, data); err != nil {
		fakeFail(err.Error())
	}
}

func fakeRead() *runnerv1.Command {
	cmd := fakeReadOrNil()
	if cmd == nil {
		fakeFail("stdin ended")
	}
	return cmd
}

func fakeReadOrNil() *runnerv1.Command {
	payload, err := frame.Read(os.Stdin)
	if errors.Is(err, io.EOF) {
		return nil
	}
	if err != nil {
		fakeFail(err.Error())
	}
	cmd := &runnerv1.Command{}
	if err := proto.Unmarshal(payload, cmd); err != nil {
		fakeFail(err.Error())
	}
	return cmd
}

func fakeFail(why string) {
	_, _ = os.Stderr.WriteString("fakerunner: " + why + "\n")
	fakeExit(2)
}

// fakeExit ends the fake runner at once. os.Exit would first wait a second in a test binary built
// with the race detector, for the races of the other goroutines to be reported.
func fakeExit(code int) {
	syscall.Exit(code)
}
