package builtin

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"unicode/utf8"

	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

type backgroundBlock struct{}

// NewBackground returns the block of the tasks the agent runs in the background, such as the
// commands it left running, shown only while one of them runs: as with the sub-agents, those ended
// stay beside the running ones until the last ends.
func NewBackground() module.Block {
	return backgroundBlock{}
}

func (backgroundBlock) ID() string   { return "background" }
func (backgroundBlock) Order() int32 { return orderBackground }
func (backgroundBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityBackgroundTasks}
}

var backgroundStatuses = map[module.BackgroundTaskStatus]hubloov1.StatusKind{
	module.BackgroundTaskRunning:   hubloov1.StatusKind_STATUS_KIND_RUNNING,
	module.BackgroundTaskSucceeded: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED,
	module.BackgroundTaskFailed:    hubloov1.StatusKind_STATUS_KIND_FAILED,
	module.BackgroundTaskStopped:   hubloov1.StatusKind_STATUS_KIND_CANCELLED,
}

func (backgroundBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.BackgroundTasks == nil {
		return nil, nil
	}
	tasks, err := in.BackgroundTasks.BackgroundTasks(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the background tasks: %w", err)
	}
	running := slices.ContainsFunc(tasks, func(t module.BackgroundTask) bool {
		return t.Status == module.BackgroundTaskRunning
	})
	if !running {
		return nil, nil
	}
	rows := make([]*hubloov1.View, 0, len(tasks))
	for _, t := range tasks {
		text, whole := firstLine(t.Command)
		if t.Status == module.BackgroundTaskUnknown || text == "" {
			continue
		}
		row := &hubloov1.Row{
			Status:        backgroundStatuses[t.Status],
			Text:          text,
			Mono:          t.Shell,
			TrailingValue: duration(t.Duration),
		}
		if !whole {
			row.Tooltip = cutText(strings.TrimSpace(t.Command), maxTooltip)
		}
		if t.Status == module.BackgroundTaskRunning && !t.Started.IsZero() {
			row.TrailingSince = timestamppb.New(t.Started)
		}
		rows = append(rows, view.Row(row))
	}
	if len(rows) == 0 {
		return nil, nil
	}
	return view.Section("Arrière-plan", "", rows...), nil
}

// The lengths, in characters, of the line of a command and of its tooltip: the app cuts the line
// to the width of the inspector, and a command may be a whole script.
const (
	maxLine    = 200
	maxTooltip = 1000
)

// firstLine returns the first line of a command that has words, its spaces folded, and whether it
// is the whole of the command.
func firstLine(command string) (string, bool) {
	command = strings.TrimSpace(command)
	first, rest, _ := strings.Cut(command, "\n")
	line := strings.Join(strings.Fields(first), " ")
	cut := cutText(line, maxLine)
	return cut, rest == "" && cut == line && line == first
}

// cutText keeps the first limit characters of text, followed by an ellipsis when it is longer.
func cutText(text string, limit int) string {
	if utf8.RuneCountInString(text) <= limit {
		return text
	}
	runes := []rune(text)
	return string(runes[:limit]) + "…"
}
