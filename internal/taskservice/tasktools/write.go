package tasktools

import (
	"context"
	"fmt"
	"strings"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/taskservice"
)

type updateTask struct {
	TaskID      string      `json:"task_id"`
	Revision    int64       `json:"revision"`
	Title       *string     `json:"title"`
	Description *string     `json:"description"`
	Status      *string     `json:"status"`
	Reason      *string     `json:"blocked_reason"`
	Folders     *[]string   `json:"folders"`
	WaitsFor    *[]string   `json:"waits_for"`
	Criteria    []criterion `json:"criteria"`
}

// NewUpdateTask returns the tool update_task, which changes what a person changes of a task by hand.
func NewUpdateTask(agents taskservice.Agents) agenttools.Tool {
	return &tool[updateTask]{
		name: "update_task", roles: []hubloov1.TaskRole{chat, panel, orchestrator, worker},
		description: "Changes a task: its title, its description, where it stands, its folders, what it waits for, its criteria. What " +
			"is left out stays as it is. A worker changes its own task alone.",
		properties: taskID + `,"revision":{"type":"integer","description":"Needed to change the title, the description or the criteria: ` +
			`the revision read_task showed, or the one the last write of yours answered. The change is refused when a text of the task ` +
			`changed since."},` +
			`"title":{"type":"string","minLength":1,"description":"A few words."},` +
			`"description":{"type":"string","description":"A short text for people, not for agents."},` +
			`"status":{"type":"string","enum":["todo","running","blocked","review","done"],"description":"Where it stands: running once ` +
			`you start the work itself, blocked when it cannot go on without someone, review once it is done and its criteria are ` +
			`proven. Talking about it or writing its brief moves nothing. Never done unless the user says it is good. The tasks above ` +
			`follow by themselves."},` +
			`"blocked_reason":{"type":"string","minLength":1,"description":"Needed with the status blocked: what is missing, and from ` +
			`whom, in one short sentence in the language of the user. The page of the task shows it to people."},` +
			`"folders":{"type":"array","items":{"type":"string"},"description":"Every folder it touches, by absolute paths, one at most ` +
			`for a sub-task without sub-tasks: ` + folder + ` It replaces the ones it has."},` +
			`"waits_for":{"type":"array","items":{"type":"string"},"description":"The ids of every task it waits for: siblings, or siblings ` +
			`of the tasks above it. It replaces the ones it has."},` + criteria,
		run: func(ctx context.Context, by taskservice.Agent, in updateTask) (string, error) {
			change := taskservice.Change{
				TaskID: in.TaskID, Revision: in.Revision, Title: in.Title, Description: in.Description, Folders: in.Folders,
				WaitsFor: in.WaitsFor, Criteria: criteriaOf(in.Criteria), BlockedReason: in.Reason,
			}
			if in.Status != nil {
				status, known := standings[*in.Status]
				if !known {
					return "", fmt.Errorf("%w: the status %q is none of todo, running, blocked, review and done", agenttools.ErrInvalidInput, *in.Status)
				}
				change.Status = &status
			}
			now, err := agents.Update(ctx, by, change)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			return fmt.Sprintf("The task is changed. It is at revision %d.", now), nil
		},
	}
}

type writeIntention struct {
	TaskID   string      `json:"task_id"`
	Revision int64       `json:"revision"`
	Document string      `json:"document"`
	Wants    []string    `json:"wants"`
	NotWants []string    `json:"not_wants"`
	Criteria []criterion `json:"criteria"`
}

// NewWriteIntention returns the tool write_brief, which replaces the intention of a task.
func NewWriteIntention(agents taskservice.Agents) agenttools.Tool {
	return &tool[writeIntention]{
		name: "write_brief", roles: []hubloov1.TaskRole{chat, worker},
		description: "Writes the brief of a task: the whole document, for the agents that will do the work and followed nothing of this " +
			"conversation, with the lines of what is wanted and not wanted that the user reads on the page of the task. It replaces the " +
			"brief the task has, so write again what still holds. Write what was decided and nothing else. A worker writes that of " +
			"its own task alone.",
		properties: taskID + `,` + revision + `,` +
			`"document":{"type":"string","minLength":1,"description":"The document, in Markdown."},` +
			`"wants":{"type":"array","items":{"type":"string","minLength":1},"description":"What is wanted, a short line each, for people."},` +
			`"not_wants":{"type":"array","items":{"type":"string","minLength":1},"description":"What is not wanted, a short line each."},` + criteria,
		required: []string{"revision", "document", "wants"},
		run: func(ctx context.Context, by taskservice.Agent, in writeIntention) (string, error) {
			now, err := agents.WriteIntention(ctx, by, taskservice.IntentionChange{
				TaskID: in.TaskID, Revision: in.Revision,
				Intention: task.Intention{Document: in.Document, Wants: in.Wants, NotWants: in.NotWants}, Criteria: criteriaOf(in.Criteria),
			})
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			return fmt.Sprintf("The brief is written. The task is at revision %d.", now), nil
		},
	}
}

type addSubtasks struct {
	TaskID   string    `json:"task_id"`
	Subtasks []subtask `json:"subtasks"`
}

type subtask struct {
	Key         string   `json:"key"`
	Title       string   `json:"title"`
	Description string   `json:"description"`
	Document    string   `json:"document"`
	Wants       []string `json:"wants"`
	NotWants    []string `json:"not_wants"`
	Criteria    []string `json:"criteria"`
	Folder      string   `json:"folder"`
	WaitsFor    []string `json:"waits_for"`
}

// NewAddSubtasks returns the tool add_subtasks, which cuts a task in one call.
func NewAddSubtasks(agents taskservice.Agents) agenttools.Tool {
	return &tool[addSubtasks]{
		name: "add_subtasks", roles: []hubloov1.TaskRole{chat, panel},
		description: "Adds sub-tasks to a task, all of them or none. They are the plan of the work: each is done by an agent of its own, " +
			"which reads its document and the briefs above it, and nothing of this conversation. Give them all in one call, in the " +
			"order they are read, and name each by a key for the others to wait for it. Make one wait for another only when it cannot " +
			"start without it: the rest runs at the same time.",
		properties: taskID + `,"subtasks":{"type":"array","minItems":1,"items":{"type":"object","properties":{` +
			`"key":{"type":"string","description":"A name of your choice, for waits_for of the others of this call."},` +
			`"title":{"type":"string","minLength":1,"description":"A few words."},` +
			`"description":{"type":"string","description":"A sentence or two, for people."},` +
			`"document":{"type":"string","description":"In Markdown, for the agent that does it: everything it cannot guess, or would take ` +
			`long to find. Why it exists, what was found in the code, the decisions and why, what the other sub-tasks use by exact name and ` +
			`format, the traps, how to prove each criterion. Never code written in advance nor obvious steps."},` +
			`"wants":{"type":"array","items":{"type":"string"},"description":"What is wanted, a short line each. Needs a document."},` +
			`"not_wants":{"type":"array","items":{"type":"string"},"description":"What is not wanted, a short line each. Needs a document."},` +
			`"criteria":{"type":"array","items":{"type":"string"},"description":"What must hold for it to be done, each one thing a proof can show."},` +
			`"folder":{"type":"string","description":"The absolute path of the one folder it is done in: needed when the ` +
			`task has several, the one of the task when left out. It is ` + folder + `"},` +
			`"waits_for":{"type":"array","items":{"type":"string"},"description":"What must be done before it starts: keys of this call, or ids of tasks."}` +
			`},"required":["title"],"additionalProperties":false}}`,
		required: []string{"subtasks"},
		run: func(ctx context.Context, by taskservice.Agent, in addSubtasks) (string, error) {
			subtasks := make([]taskservice.Subtask, len(in.Subtasks))
			for i, s := range in.Subtasks {
				subtasks[i] = taskservice.Subtask{
					Key: s.Key, Title: s.Title, Description: s.Description, Criteria: s.Criteria, Folder: s.Folder, WaitsFor: s.WaitsFor,
					Intention: task.Intention{Document: s.Document, Wants: s.Wants, NotWants: s.NotWants},
				}
			}
			added, err := agents.AddSubtasks(ctx, by, in.TaskID, subtasks)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			var out strings.Builder
			out.WriteString("The sub-tasks are added:\n")
			for _, it := range added {
				fmt.Fprintf(&out, "- %s %q\n", it.GetId(), it.GetTitle())
			}
			return out.String(), nil
		},
	}
}

type addFolders struct {
	TaskID  string   `json:"task_id"`
	Folders []string `json:"folders"`
}

// NewAddFolders returns the tool add_folders, which adds to a task folders the user did not choose. The
// permission mode of the session decides its calls, since every agent of the task is given its folders.
func NewAddFolders(agents taskservice.Agents) agenttools.Tool {
	return &tool[addFolders]{
		name: "add_folders", roles: []hubloov1.TaskRole{panel}, guarded: true,
		description: "Adds folders of this Mac to a task, besides those it has: it removes none. Each lies in a git repository already on " +
			"this Mac, and in the clone itself, never in a linked worktree. The user may be asked to approve the whole list at once: check " +
			"every path first, then give them all in one call. One that cannot be added is left out with the reason, and the others are added.",
		properties: taskID + `,"folders":{"type":"array","minItems":1,"items":{"type":"string"},"description":"The absolute paths of the folders ` +
			`to add, through no symbolic link. A sub-task without sub-tasks holds one at most: add several to the task above it."}`,
		required: []string{"folders"},
		run: func(ctx context.Context, by taskservice.Agent, in addFolders) (string, error) {
			added, err := agents.AddFolders(ctx, by, in.TaskID, in.Folders)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			return became(added), nil
		},
	}
}

// became writes what became of the folders an agent asked to add.
func became(added *taskservice.FoldersAdded) string {
	var out strings.Builder
	if title := added.Task.GetTitle(); len(added.Added) == 0 {
		fmt.Fprintf(&out, "Nothing was added to %q.\n", title)
	} else {
		fmt.Fprintf(&out, "Added to %q:\n", title)
	}
	list := func(folders []*hubloov1.TaskFolder) {
		for _, f := range folders {
			fmt.Fprintf(&out, "- %s (%s)\n", f.GetName(), f.GetPath())
		}
	}
	list(added.Added)
	if len(added.Held) > 0 {
		out.WriteString("It had already:\n")
		list(added.Held)
	}
	if len(added.LeftOut) > 0 {
		fmt.Fprintf(&out, "Left out:\n- %s\n", strings.Join(added.LeftOut, "\n- "))
	}
	return out.String()
}

type addArtefact struct {
	Path string `json:"path"`
	URL  string `json:"url"`
	Name string `json:"name"`
}

// NewAddArtefact returns the tool add_artefact, which adds a file or a link to the artefacts.
func NewAddArtefact(agents taskservice.Agents) agenttools.Tool {
	return &tool[addArtefact]{
		name: "add_artefact", roles: []hubloov1.TaskRole{chat, panel, orchestrator, worker, reviewer},
		description: "Adds a file or a link to the artefacts of the task: a mockup, a capture, a recording, the output of the tests. Every task " +
			"of the tree sees it. A file is copied, so it may go afterwards. The same name added again is the next version of the same " +
			"artefact. Give its id to prove_criterion when it proves one.",
		properties: `"path":{"type":"string","description":"The absolute path of the file. Give this or url."},` +
			`"url":{"type":"string","description":"The http or https address of the link. Give this or path."},` +
			`"name":{"type":"string","description":"The name shown, which says what it is; that of the file, or the host of the address, when left out."}`,
		run: func(ctx context.Context, by taskservice.Agent, in addArtefact) (string, error) {
			added, err := agents.AddArtefact(ctx, by, taskservice.Addition{Path: in.Path, URL: in.URL, Name: in.Name})
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			return fmt.Sprintf("The artefact %s %q is added, version %d: %s", added.GetId(), added.GetName(), added.GetVersion(),
				added.GetPath()+added.GetUrl()), nil
		},
	}
}

type proveCriterion struct {
	CriterionID string `json:"criterion_id"`
	ArtefactID  string `json:"artefact_id"`
}

// NewProveCriterion returns the tool prove_criterion, which gives a criterion its proof.
func NewProveCriterion(agents taskservice.Agents) agenttools.Tool {
	return &tool[proveCriterion]{
		name: "prove_criterion", roles: []hubloov1.TaskRole{chat, orchestrator, worker},
		description: "Marks a criterion as met, with the artefact that proves it. Add the proof with add_artefact first: a capture, a recording, " +
			"the output of a run, which shows by itself that the criterion holds. It reaches the criteria of the tasks above too.",
		properties: `"criterion_id":{"type":"string","description":"The criterion, such as crt_01…, as read_task shows it."},` +
			`"artefact_id":{"type":"string","description":"The artefact that proves it, such as art_01…"}`,
		required: []string{"criterion_id", "artefact_id"},
		run: func(ctx context.Context, by taskservice.Agent, in proveCriterion) (string, error) {
			it, err := agents.ProveCriterion(ctx, by, in.CriterionID, in.ArtefactID)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			return fmt.Sprintf("The criterion is proven: %d of %d criteria of %q are met.", met(it), len(it.GetCriteria()), it.GetTitle()), nil
		},
	}
}

type recordPullRequest struct {
	TaskID string `json:"task_id"`
	URL    string `json:"url"`
	Title  string `json:"title"`
}

// NewRecordPullRequest returns the tool record_pull_request, which links a pull request to a task.
func NewRecordPullRequest(agents taskservice.Agents) agenttools.Tool {
	return &tool[recordPullRequest]{
		name: "record_pull_request", roles: []hubloov1.TaskRole{chat, orchestrator},
		description: "Links a pull request to the task it was made for, so that the user finds it on its page. Call it as soon as you open one, " +
			"and again when its title changes.",
		properties: taskID + `,"url":{"type":"string","description":"Its address, such as https://github.com/owner/name/pull/12."},` +
			`"title":{"type":"string","minLength":1,"description":"Its title."}`,
		required: []string{"url", "title"},
		run: func(ctx context.Context, by taskservice.Agent, in recordPullRequest) (string, error) {
			recorded, err := agents.RecordPullRequest(ctx, by, in.TaskID, in.URL, in.Title)
			if err != nil {
				return "", err //nolint:wrapcheck // the error of the tasks, told or kept by Call
			}
			return fmt.Sprintf("The pull request %s#%d is linked to the task.", recorded.GetRepository(), recorded.GetNumber()), nil
		},
	}
}
