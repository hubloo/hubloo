package tasktools

import (
	"context"
	"fmt"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskservice"
)

type readTask struct {
	TaskID string `json:"task_id"`
}

// NewReadTask returns the tool read_task, which returns everything a task holds in one text.
func NewReadTask(agents taskservice.Agents) agenttools.Tool {
	return &tool[readTask]{
		name: "read_task", roles: []hubloov1.TaskRole{chat, panel, orchestrator, worker, reviewer},
		description: "Reads everything a task holds: where it is and stands, its description, the briefs of the tasks above it " +
			"in full, its own, its criteria, its sub-tasks with what they wait for, the artefacts with their paths, the pull requests " +
			"and the comments. Read the task of this session before you answer or change anything, and again when a write is refused " +
			"because it changed. A sub-task is read whole with its task_id.",
		properties: taskID,
		run: func(ctx context.Context, by taskservice.Agent, in readTask) (string, error) {
			reading, err := agents.Read(ctx, by, in.TaskID)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			return page(reading), nil
		},
	}
}

// standings are the statuses as the agents read and write them.
var standings = map[string]hubloov1.TaskStatus{
	"todo":    hubloov1.TaskStatus_TASK_STATUS_TODO,
	"running": hubloov1.TaskStatus_TASK_STATUS_RUNNING,
	"blocked": hubloov1.TaskStatus_TASK_STATUS_BLOCKED,
	"review":  hubloov1.TaskStatus_TASK_STATUS_REVIEW,
	"done":    hubloov1.TaskStatus_TASK_STATUS_DONE,
}

func standing(status hubloov1.TaskStatus) string {
	for name, one := range standings {
		if one == status {
			return name
		}
	}
	return "unknown"
}

// whereIs tells where a task stands, with what blocks it.
func whereIs(it *hubloov1.Task) string {
	if it.GetBlockedReason() == "" {
		return standing(it.GetStatus())
	}
	return standing(it.GetStatus()) + ", because: " + it.GetBlockedReason()
}

// page writes a task in one text. The documents, whose headings would mix with those of the page, stand
// between tags.
func page(r *taskservice.Reading) string {
	p := &pages{tree: r.Tree}
	it := r.Task
	p.line("# %s", it.GetTitle())
	p.line("")
	p.line("- Task: %s, revision %d", it.GetId(), r.Revision)
	p.line("- Status: %s", whereIs(it))
	path := []string{r.Space}
	for _, above := range r.Above {
		path = append(path, fmt.Sprintf("%s (%s)", above.Task.GetTitle(), above.Task.GetId()))
	}
	p.line("- Path: %s", strings.Join(append(path, it.GetTitle()), " > "))
	p.line("- Folders: %s", orNone(folders(it)))
	if r.Folder != "" {
		p.line("- This chat works for the folder %s: name it so, never the worksite you are in", r.Folder)
	}
	if len(r.OtherFolders) > 0 {
		p.line("- You can also read %s, but change nothing there: they hold the uncommitted work of the user, and a change in one of them is "+
			"a sub-task of its own", strings.Join(r.OtherFolders, ", "))
	}
	p.line("- Waits for: %s", orNone(p.waits(it)))

	p.section("Description", it.GetDescription() == "")
	p.text(it.GetDescription())

	p.section("Briefs of the tasks above", len(r.Above) == 0)
	for _, above := range r.Above {
		p.line("### %s (%s)", above.Task.GetTitle(), above.Task.GetId())
		p.intention(above.Task, above.Document)
	}
	p.section("Brief", false)
	p.intention(it, r.Document)

	p.section("Criteria", len(it.GetCriteria()) == 0)
	p.criteria(it)
	for _, above := range r.Above {
		if len(above.Task.GetCriteria()) > 0 {
			p.line("### Of %s (%s)", above.Task.GetTitle(), above.Task.GetId())
			p.criteria(above.Task)
		}
	}

	p.section("Sub-tasks", len(r.Tree.Subtasks(it.GetId())) == 0)
	p.subtasks(it.GetId(), "")

	p.section("Artefacts", len(r.Artefacts) == 0)
	for _, a := range r.Artefacts {
		p.line("- %s %q, version %d: %s", a.GetId(), a.GetName(), a.GetVersion(), a.GetPath()+a.GetUrl())
	}
	p.section("Pull requests", len(it.GetPullRequests()) == 0)
	for _, pr := range it.GetPullRequests() {
		p.line("- %s#%d %q: %s", pr.GetRepository(), pr.GetNumber(), pr.GetTitle(), pr.GetUrl())
	}
	p.section("Comments of the user", len(r.Comments) == 0)
	for _, c := range r.Comments {
		p.line("- %s: %s", c.GetCreateTime().AsTime().Format(time.DateTime), indented(c.GetText(), "  "))
	}
	return p.String()
}

// pages is a text being written about a task of a tree.
type pages struct {
	strings.Builder
	tree *task.Tree
}

func (p *pages) line(format string, args ...any) { fmt.Fprintf(p, format+"\n", args...) }

// text writes a text as a paragraph, nothing when it is empty.
func (p *pages) text(text string) {
	if text != "" {
		p.line("%s", text)
	}
}

// section starts a section, which says when it holds nothing.
func (p *pages) section(title string, empty bool) {
	p.line("\n## %s\n", title)
	if empty {
		p.line("None.")
	}
}

func (p *pages) intention(it *hubloov1.Task, document string) {
	if document == "" {
		p.line("Not written yet.")
		return
	}
	for _, side := range []struct {
		title string
		lines []string
	}{{"Wanted:", it.GetWants()}, {"Not wanted:", it.GetNotWants()}} {
		if len(side.lines) > 0 {
			p.line("%s\n- %s\n", side.title, strings.Join(side.lines, "\n- "))
		}
	}
	p.line("<document task=%q>\n%s\n</document>", it.GetId(), document)
}

func (p *pages) criteria(it *hubloov1.Task) {
	for _, c := range it.GetCriteria() {
		mark, proof := " ", ""
		if c.GetDone() {
			mark, proof = "x", " (met, as the user says)"
		}
		if c.GetProofArtefactId() != "" {
			proof = " (proven by " + c.GetProofArtefactId() + ")"
		}
		p.line("- [%s] %s: %s%s", mark, c.GetId(), indented(c.GetText(), "  "), proof)
	}
}

// subtasks writes the tasks under one, whatever their depth.
func (p *pages) subtasks(taskID, indent string) {
	for _, sub := range p.tree.Subtasks(taskID) {
		p.line("%s- %s %q: %s", indent, sub.GetId(), sub.GetTitle(), whereIs(sub))
		inner := indent + "  "
		if waits := p.waits(sub); waits != "" {
			p.line("%sWaits for: %s", inner, waits)
		}
		if held := folders(sub); held != "" {
			p.line("%sFolder: %s", inner, held)
		}
		if all := len(sub.GetCriteria()); all > 0 {
			p.line("%sCriteria: %d of %d met", inner, met(sub), all)
		}
		if text := sub.GetDescription(); text != "" {
			p.line("%s%s", inner, indented(text, inner))
		}
		p.subtasks(sub.GetId(), inner)
	}
}

// waits names the tasks a task waits for.
func (p *pages) waits(it *hubloov1.Task) string {
	var names []string
	for _, id := range it.GetWaitsForIds() {
		other := p.tree.Task(id)
		names = append(names, fmt.Sprintf("%q (%s, %s)", other.GetTitle(), id, standing(other.GetStatus())))
	}
	return strings.Join(names, ", ")
}

func folders(it *hubloov1.Task) string {
	names := make([]string, len(it.GetFolders()))
	for i, f := range it.GetFolders() {
		names[i] = fmt.Sprintf("%s (%s)", f.GetName(), f.GetPath())
	}
	return strings.Join(names, ", ")
}

// met returns how many criteria of a task are met.
func met(it *hubloov1.Task) int {
	n := 0
	for _, c := range it.GetCriteria() {
		if c.GetDone() {
			n++
		}
	}
	return n
}

func orNone(text string) string {
	if text == "" {
		return "none"
	}
	return text
}

// indented keeps the lines of a text after its first within the item of a list.
func indented(text, indent string) string { return strings.ReplaceAll(text, "\n", "\n"+indent) }
