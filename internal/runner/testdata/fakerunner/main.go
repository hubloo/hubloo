// Command fakerunner stands in for hubloo-runner in the tests of the launcher: it speaks the same
// frames without an agent. The model of Start chooses how it behaves:
//
//   - "": answers Ready, echoes each Send as an AgentMessage, honours Stop;
//   - "stubborn": ignores Stop and the end of stdin;
//   - "deaf": stops reading its commands after Ready.
//
// The text of a Send triggers the rest: "crash" exits with status 3, "stderr" writes to stderr,
// "garbage" writes a frame that is no event, "spawn" starts a child and answers its pid.
package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"time"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	"github.com/hubloo/hubloo/pkg/kit/frame"
)

func main() {
	if len(os.Args) > 1 && os.Args[1] == "--version" {
		_, _ = os.Stdout.WriteString("hubloo-runner 1.2.3 (claude code 2.1.300)\n")
		return
	}
	first := read()
	start := first.GetStart()
	if start == nil {
		fail("the first command is not Start")
	}
	emit(&runnerv1.Event{Event: &runnerv1.Event_Ready{Ready: &runnerv1.Ready{RunnerVersion: "fake", ClaudeCodeVersion: "2.1.300"}}})
	startJSON, _ := protojson.Marshal(start)
	message(string(startJSON))
	switch start.GetModel() {
	case "deaf":
		time.Sleep(time.Hour)
	case "stubborn":
		for {
			cmd := readOrNil()
			if cmd == nil {
				time.Sleep(time.Hour)
			}
			if cmd.GetSend() != nil {
				handle(cmd.GetSend().GetText())
			}
		}
	}
	for {
		cmd := readOrNil()
		if cmd == nil {
			return
		}
		switch {
		case cmd.GetStop() != nil:
			emit(&runnerv1.Event{Event: &runnerv1.Event_Exited{Exited: &runnerv1.Exited{Reason: "stopped"}}})
		case cmd.GetSend() != nil:
			handle(cmd.GetSend().GetText())
		}
	}
}

func handle(text string) {
	switch text {
	case "crash":
		os.Exit(3)
	case "stderr":
		_, _ = os.Stderr.WriteString("a warning\n" + strings.Repeat("x", 10_000) + "\nafter\n")
	case "garbage":
		_ = frame.Write(os.Stdout, []byte{0xff, 0xff, 0xff})
	case "spawn":
		child := exec.Command("sleep", "60")
		if err := child.Start(); err != nil {
			fail(err.Error())
		}
		message(fmt.Sprint(child.Process.Pid))
	default:
		message(text)
	}
}

func message(json string) {
	emit(&runnerv1.Event{Event: &runnerv1.Event_AgentMessage{AgentMessage: &runnerv1.AgentMessage{Json: json}}})
}

func emit(event *runnerv1.Event) {
	data, err := proto.Marshal(event)
	if err != nil {
		fail(err.Error())
	}
	if err := frame.Write(os.Stdout, data); err != nil {
		fail(err.Error())
	}
}

func read() *runnerv1.Command {
	cmd := readOrNil()
	if cmd == nil {
		fail("stdin ended")
	}
	return cmd
}

func readOrNil() *runnerv1.Command {
	payload, err := frame.Read(os.Stdin)
	if errors.Is(err, io.EOF) {
		return nil
	}
	if err != nil {
		fail(err.Error())
	}
	cmd := &runnerv1.Command{}
	if err := proto.Unmarshal(payload, cmd); err != nil {
		fail(err.Error())
	}
	return cmd
}

func fail(why string) {
	_, _ = os.Stderr.WriteString("fakerunner: " + why + "\n")
	os.Exit(2)
}
