# Tasks

A task is something to do, cut into sub-tasks as deep as it needs. Every task is the same, whatever
its depth; one without a parent belongs to a space. The tasks are those of the service of this Mac,
for the user of the app: nothing is shared, and no other machine holds them.

## The pieces

| Piece                     | Role                                                                          |
| ------------------------- | ----------------------------------------------------------------------------- |
| `internal/task`           | the interfaces and the rules: how a task follows its sub-tasks, what may wait |
| `internal/task/sqlite`    | the spaces, the tasks and what they hold, in the database of the service      |
| `internal/task/osfs`      | the files of the artefacts, in `artefacts/` of the data directory             |
| `internal/taskservice`    | the commands, in units of work with the event that announces them             |
| `internal/taskrun`        | the executions: what each knows, and the rules that say what follows          |
| `internal/taskrunservice` | the execution at work: its sessions, their messages, the stops and restarts   |
| `internal/api/tasks.go`   | the routes of `TaskService` (`proto/hubloo/v1/task.proto`)                    |
| `swift/Kit/…/Tasks`       | `TaskBoard`, what the app holds of the tasks, and its commands                |
| `swift/Features/…/Tasks`  | the screens; `TaskNavigation` (`FeatureCore`) says which one shows            |

## The rules

- **Status.** To do, in progress, blocked, to review, done. The user sets it at any time. As a direct
  sub-task changes status, comes or goes, its parent takes the first that applies: blocked when one
  is, in progress when one is, to review when all are done; one that was blocked, to review or done
  goes back to in progress when a sub-task is to review, or when it was blocked and a sub-task is
  done, else to do; any other keeps its status (`task.Follow`). The parents follow in turn. A status set
  by hand holds until then. A task being executed takes its status from its execution instead (below).
- **What blocks a task** is `Task.blocked_reason`, one line in the words of whoever blocked it. The user
  may leave it out; an agent has to give it, with `update_task` as with `block_task`, or nothing is
  blocked. The repository lets go of it as the task leaves blocked. The agents of an execution that
  cannot go on without the user are in `Task.blocked_agents`, with why and with their session
  (`Execution.BlockedAgents`), read as the task is shown and never kept with it.
- **Approving** a task to review sets it done, and with it the tasks under it that are to review.
- **Waiting.** A task may wait for its siblings and for those of the tasks above it, never for one
  that cannot be done before it: the service says which (`Task.can_wait_for_ids`), and the app offers
  those alone. A wait ends once the other task is done.
- **Folders.** A sub-task that holds none has one folder at most; any other task has several, and the
  app adds those of the tasks under it. A folder is kept by its path on this Mac, as the app knew it when
  the user chose it, or as the service read it when an agent named it.
- **Order.** A new task comes first in its space, a new sub-task last in its parent: that is the order of
  the service. The one the user gives by dragging is theirs alone, in the settings of the app
  (`ManualOrder.tasks`), never in the service: the boards and the sidebar show it (`TaskOrder`), and a
  task it does not hold follows the order of the service. The columns of a board share it, so a task
  keeps its rank as its status changes. No agent reads it: the waits alone say what comes first. It lets
  go of the tasks the user deletes, and past a thousand of those moved longest ago; the ones this
  service does not know stay, since the settings sync and another Mac may hold them. `PlaceTask`
  still moves a task in the order of the service, which the app no longer asks for.
- **Deleting** is for good: the rows go at once with everything under them, and no event ever held
  their content. Their chats stay, but for the small ones (below).

## Events

A change is told by `TaskChanged`, which names the space and the task and never what they hold: the
app reads them again. The event log so keeps nothing of a task deleted, and an edit never adds a
copy of the task to it. `TaskBoard` reads the space that changed and the page shown, one read at a
time, the changes that come meanwhile being read together by the next.

## Artefacts

- An artefact belongs to the task at the top, so every task under it sees it. One of the same kind
  and name added again is its next version; the app shows the latest.
- The file is the body of `POST /v1/tasks/{task_id}/artefacts/file`, read as it comes, 4 GB at most.
  It is written before the unit of work that names it, under a temporary name first.
- The files lie in `artefacts/<uuid>/<uuid>.<extension>`, folders `0700` and files `0600`, one folder
  per task at the top. The names say nothing of what the files hold; the extension stays, so that
  the agents and the Mac open them by their path. The database alone knows their names.
- They are in clear, unlike the database: an exception to the rule on what is stored, which the
  owner accepted (AGENTS.md).
- Deleting a task at the top deletes its folder. The service deletes, as it starts, every file no
  version names: what a crash or a failed deletion left behind.

## What a task says

- Its description is for people. Its **brief** is for the agents, and `intention` is its name in the
  code and the contract alone, never on a screen nor in a text an agent reads: a document in Markdown, read
  apart (`GetIntention`), and the lines of what is wanted and not wanted, which the page shows.
- A **criterion** is met by its proof, an artefact of the task at the top, or because the user ticked
  it. One no longer met loses its proof, and so does one an agent writes in other words.
- A **pull request** is a link to a task, one per repository and number, and nothing of its state.
- The **revision** of a task counts the changes of what it says: its title, its description, its
  intention, the texts of its criteria. The app never sees it. An agent gives the one it read to
  change one of those, and is refused when the user, or another agent, wrote since.

## The chats of a task

A chat of a task is a session like any other, with a task and a role (`Session.task_id`,
`task_role`). The role decides the text its agent starts with (`internal/tasktext`), added to the
instructions of Hubloo, and the tools it has. An ordinary session has neither.

| Role           | Opened by                 | Does                                             |
| -------------- | ------------------------- | ------------------------------------------------ |
| `CHAT`         | the user, from the task   | discusses, writes the brief, cuts the task       |
| `PANEL`        | the user, beside the page | changes what the user could change there by hand |
| `ORCHESTRATOR` | the execution             | starts the sub-tasks and gathers their work      |
| `WORKER`       | the execution             | does one sub-task                                |
| `REVIEWER`     | the execution             | reads one pull request                           |

- The app asks for the first two alone. The small chat works in the folder itself, never in a
  worksite: it touches no code. So the merge of a pull request of that folder never archives it. The
  lists of sessions leave it out, and so does the search, archived or not.
- The agents of the first two are given, besides the folder they work for, the others their task
  touches: its own, and those of the tasks under it (`taskservice.OtherFolders`). They are the folders of
  the user as they are: no worksite is prepared for them. One that is gone is left out, and so is one
  that holds the folder the agent works in. One the task touches since the agent started is given with
  the next message: an agent at rest starts again with it, and one at work, in the background too, is
  never interrupted for it.
- They read these folders and change nothing there: the service keeps them apart from the sites the
  driver of an execution works in (`OtherFolders.Reads`), and the runner denies the tools that edit files
  (Edit, Write, NotebookEdit) under each, by rules of Claude Code that hold in every permission mode
  (`apps/runner/src/folders.ts`). A shell command can still write there: only the words of `read_task`
  ask them not to.
- A duplicate or a fork is a chat of the same task; that of a session of an execution is a `CHAT`.
- `Task.session_id`, which "open the chat" shows, is the latest session created for the task, the
  small chat and the reviewers left out.
- A message of the user in the chat of a blocked task puts it back in progress, unless a sub-task is
  what blocks it: the question is in the chat of that one. In the one chat of an execution, it is the
  sub-task the chat does that goes on. Neither the first message of a new chat, nor the small chat,
  nor a reviewer answers a task. A message changes no other status: the agent says with `update_task`
  that it works on the task, or that it is to review.
- Deleting a task, or a space, makes its chats ordinary sessions in the same unit of work, each told
  by its session event and left where it stands in the lists. Their agents then stop behind the
  answer: the next message starts one with neither the text nor the tools. The small chat alone is
  deleted for good with its task, as a session the user deletes: nothing else shows it.
- **A chat may start without a word of the user** (`CreateSessionRequest.task_start`): the service writes
  the message that starts its agent, beside the texts of the roles (`tasktext.Start`), in English and
  with the language of the app, which the request gives since nothing the user wrote tells it. Such a
  request has no message of its own, and is for a `CHAT` alone. The session keeps what it started on
  (`Session.task_start`), and so does its fork; its duplicate, whose conversation is empty, does not.
- That message is one of the service, as those of an execution: signed by Hubloo (`UserMessage.sender`),
  the apps show it and the search finds it. It names the task (`tasktext.Name`), then says in a few plain
  lines what to do, as its reader is the user too. It names no session, which its agent or the first
  message of the user names, and answers nothing the task waits for. Older services marked it
  `UserMessage.hidden`, which nothing reads any more.
- `sessionservice` knows a task by its identifier alone, and asks its title only to name it in that
  message. It declares what it asks of the tasks
  (`sessionservice.Tasks`), `taskservice` what it asks of the sessions (`taskservice.Chats`), and
  `internal/app` gives each to the other. Both work in the unit of work they are handed.

## The tools of the agents

A tool of the tasks implements `agenttools.TaskTool`, which names its roles: `Registry.Tools(role)`
offers it to them alone, and `Registry.Call` refuses it to any other session as a tool that does not
exist. Those that read and write the tasks are in `internal/taskservice/tasktools`, on
`taskservice.Agents`, which holds the rules.

| Tool                  | `CHAT` | `PANEL` | `ORCHESTRATOR` | `WORKER` | `REVIEWER` |
| --------------------- | :----: | :-----: | :------------: | :------: | :--------: |
| `read_task`           |   ✓    |    ✓    |       ✓        |    ✓     |     ✓      |
| `update_task`         |   ✓    |    ✓    |       ✓        | its own  |            |
| `write_brief`         |   ✓    |         |                | its own  |            |
| `add_subtasks`        |   ✓    |    ✓    |                |          |            |
| `add_folders`         |        |    ✓    |                |          |            |
| `add_artefact`        |   ✓    |    ✓    |       ✓        |    ✓     |     ✓      |
| `prove_criterion`     |   ✓    |         |       ✓        |    ✓     |            |
| `record_pull_request` |   ✓    |         |       ✓        |          |            |

- A tool reaches the tree of the task at the top of its session, and nothing else. Without a
  `task_id`, it acts on the task of the session.
- `read_task` returns everything in one text, the documents of the tasks above in full. A sub-task is
  read whole by its own identifier. It names to a `CHAT` the folder it works for, and to it and a
  `PANEL` the others they are given, which they read and change nothing in, since these hold the
  uncommitted work of the user. A change in one of them is a sub-task of its own.
- `add_subtasks` writes a whole cut, or nothing. The sub-tasks name each other by a key of the call. One
  that names no folder takes the only one of the task; of a task with several, the agent has to name one.
- `add_artefact` copies a file by its absolute path. A folder is named by its absolute path too; one
  in the worksite of the session becomes that of the user, which outlives it.
- The user chooses the folders of a task, on its page, since its agents are given them. With
  `update_task` and `add_subtasks`, an agent names only one that a task of its tree holds, the one its
  session works for, or a place inside one of them, once the symbolic links are followed; any other is
  refused (`agents.place`). The folder of the small chat does not count: it may be the home folder,
  which nobody chose.
- The small chat alone, among the agents, adds a folder the user did not choose, with `add_folders`,
  the one way in: the tasks hold it from then on, and every agent may name it. It removes none. The
  folder is a git repository already on this Mac, or a place inside one, and never a linked worktree, as
  the environments of Colony are: the clone is what counts. One that may not be added is left out, and
  the answer says why; the others are added all the same. A sub-task without sub-tasks that would hold
  several is refused them all. The agent finds the clones itself, in the shell, by their remote
  (`internal/tasktext/texts/panel.md`): the service searches nothing, clones nothing and makes no folder.
- `add_folders` is the one tool of Hubloo the permission mode of the session decides (`agenttools.Guarded`,
  `ToolDefinition.follows_permission_mode`), as it does the tools of Claude Code: nothing to approve in
  bypass, the check of the auto mode in auto, else one request that shows the whole list, which reaches
  the app as any other under the name `mcp__hubloo__add_folders`. The user answers before the service
  looks at the paths, hence an answer for each folder rather than a refusal of the call, and a path that
  leads elsewhere through a symbolic link is left out: what is added is what the user was shown. Every
  other tool runs without asking, whatever the mode.
- A worker proves the criteria of its task, and of those above and under it. It never sets where its
  task stands, nor does an orchestrator while its execution is under way: the tools of the execution
  do. An orchestrator sets no task done, even after.
- No tool deletes, comments or starts an execution. A criterion is so added or written in other words,
  and the user alone removes one.
- What an agent may not have is refused in words it can act on (`taskservice.Reason`). Of any other
  failure, it reads that the tool failed and nothing more.

## The execution

The user launches the sub-tasks of a task: with an agent each, in parallel, and an orchestrator that
gathers their work, or in one chat that does them one after the other. What drives it is an agent; what
it knows is in the database (`task_executions` and the tables beside it), never in a conversation.

- **What decides** is `taskrun.Execution.Advance`, without any I/O: from the tasks and the sessions as
  they stand, it says which statuses change and what the driver, the orchestrator or the one chat, has
  to be told. The service calls it after each change of a task or of a session of a task, and as it
  starts. An event only wakes it: one that is missed is made up for by the next.
- **Ready** is a sub-task present at the launch, to do, whose waits are over. All that is ready starts,
  without a limit. One added since, or put back to do, is held until the next resume or launch. One the
  user takes in hand is left alone.
- **The task** is blocked while a sub-task or one of its agents is, else in progress. It is to review
  once everything is gathered, every pull request approved, and every criterion of the task met. A
  criterion without proof blocks it, and the driver is told which. When only held sub-tasks are left,
  the execution ends and the task is to do.
- **Blocked** is a sub-task whose agent asked a question (`block_task`), waits for a permission or a
  card, failed, or stopped for five seconds without a word on where it stands; for half an hour while
  its own work goes on in the background, a command or a sub-agent, as the inspector knows it
  (`Inspector.WorksBehind`). The next message of the user, or its agent working again, puts it back in
  progress. The orchestrator hears of all but the last cause.
- **Messages** of the service and between the agents are kept (`task_messages`), given in their order,
  and once each: after a restart, an agent is told only what it was not. `UserMessage.sender` signs
  them. The orchestrator reads what follows from its own calls in their answers.
- **Pausing** starts no new agent, and what runs goes to its end: a review asked for meanwhile starts at
  the resume. **Resuming** takes in what was held.
- **Leaving in progress** by hand, or through a chat of the user, interrupts the agents of the task and
  of its sub-tasks, whatever its new status. On the task launched, it ends the execution, and the
  sub-tasks that ran are to do. No agent is woken for it: what it did not read waits for the next
  message of the user in its chat. Deleting the chat that drives the execution does the same.
- **Launching again** opens a new orchestrator, in the site of the one before while its pull request is
  not merged. A sub-task begun before starts again from the branch of the task, its agent told the
  branch where another left it.

### Where the agents work

The first site of each project is that of the task: its branch is the branch of the task. The
orchestrator works in the site of the first project, and is given the others as additional folders. The
sites of its agents are branched from them (`Sites.Branch`), and so is the chat the user opens on a
sub-task: once that one is done, the orchestrator gathers its branch too. A reviewer works in the site
of its pull request itself. A project is the repository of a folder, by its remote, else its path.

A sub-task about a project the launch did not know, taken in by a resume, starts once the site of that
project is prepared, one for all the sub-tasks about it. The orchestrator is told where, as in its first
message, and is given the folder as its agent starts: one at rest is stopped for it, one at work has it
the next time.

`mark_merged` asks for an open pull request of the repository first, unless the sub-task changed
nothing. Work merged after a review asks for another.

A project without Colony, or that Colony fails, has no site: its agents start in the folder of the user,
and are told that others do too, and that its branch and what the user did not commit stay as they are.
Hubloo makes no worktree and no branch there, and asks for no pull request; one they record is reviewed
as any other, once nothing is left to gather in its repository.

### The tools of the execution

They are in `internal/taskrun/runtools`. They change what is kept, and `taskrunservice` does the rest
behind them: a tool cannot need the sessions, which need the tools.

| Tool             | `ORCHESTRATOR` | `WORKER` | `REVIEWER` |
| ---------------- | :------------: | :------: | :--------: |
| `block_task`     |       ✓        |    ✓     |            |
| `finish_subtask` |                |    ✓     |            |
| `message_agent`  |       ✓        |    ✓     |     ✓      |
| `start_subtasks` |       ✓        |          |            |
| `mark_merged`    |       ✓        |          |            |
| `start_review`   |       ✓        |          |            |
| `finish_review`  |                |          |     ✓      |

### Its sessions

`SessionService.OpenForTask` opens them, and nothing else gives their roles. The orchestrator takes the
settings the app sends, the others copy its own, secrets included, as a duplicate does. A session asks
`sessionservice.TaskFolders` where it works. Its first message starts its agent.

None is archived as its pull request merges. Once the task is done and all its pull requests are
merged, all are archived together, when the settings they were launched with ask for it. A worksite two
sessions hold is let go with the last.

## The screens

- The switch under the name of the app goes between the chats and the tasks. While the tasks show, no
  session does but the small chat of the page: each may notify, and the inspector hides. Opening a
  chat, a new session or the search goes back to the chats.
- An agent of an execution ends its turn each time it leaves the hand to another. That end notifies once
  its task waits for the user alone (`WaitingTasks`): a sub-task in the name of its chat, the task in
  that of the one that leads it. A permission, a question card and a failure always notify. The orange
  dot of a chat in the lists follows the same rule.
- The sidebar lists the spaces, or the sub-tasks of one task under a line back, one level at a time. A
  space says how many of its tasks are done and never where they stand, which its board shows.
  It follows the page (`TaskNavigation.level(in:)`): a task without sub-tasks leaves it as it is.
- The board of a space has a column per status, and so has that of the sub-tasks on the page of a task
  (`TaskColumns`). A card dragged leaves its place, and the cards move apart where it would fall
  (`CardDrag`); near an edge, the page scrolls under it (`EdgeScroller`). Dropped above or under
  another, it takes that place; in another column, its status too. In its own column, no status is ever
  sent: one set by hand may stop agents. Both show at once, the status on the board of the app
  (`TaskBoard.moveTask`) and the place in the settings, and go back together when the service
  refuses the status.
- The page of a task is edited where it stands (`EditableText`): Return, leaving the field or leaving
  the page keeps the text, Escape gives it up. A text the service refuses, or cannot be asked to keep,
  comes back in its field. A comment written and not sent waits for its page to show again, until the
  app quits, and so does what is written in the small chat. A menu entry is a label alone, and no text explains the page.
- A blocked task says first what blocks it (`BlockersSection`): what is written of it, or its agents that
  wait, each with a button to its chat, then the blocked tasks under it, whatever their depth, each with
  what blocks it. A task above never repeats it as its own. The cards and the sidebar say nothing of it.
- A change of the status, the folders or the waits, a tick or a drag the service refuses says so in an
  alert (`TaskNavigation.send`), and the page shows what the service holds. So does an order the settings
  cannot keep.
- The card of a sub-task, on the board as in the graph, opens its page, as the sidebar does. "Open the
  chat" goes from there to the chat that does it, once there is one.
- Escape goes back: to where a card or the path was followed from, else to the place above. In a chat
  opened from the tasks, by a card or "Open the chat", an Escape the chat has no use for goes back to
  them (`returnToTasks`): one that stops the agent, closes a list or finds something written does what
  it does in any chat, and a second press at once still starts the rewind.
- The tile of an artefact shows what its file looks like (`ArtefactLook`): the start of a text, the
  first page of a document, an image, a frame of a video with its length; Quick Look shows it under
  the name it was added with.
- No space is made for the user: without any, the page offers to make one (`StartPage`).

## The chats and the execution, in the app

- **The folders first.** A chat never chooses the folders of its task. "New chat", "Add a
  brief…" and "Start the execution" go through `FolderGate`: on a task that touches no folder, a
  sheet asks for them, and what was asked opens once they are written on the task, or not at all. A
  sub-task that holds none takes one folder, that of the task above it without asking when it touches
  a single one. A folder picked on the disk joins the list of the user, as that of a new chat does. A
  task that has its folders is never asked: its page changes them, and so does its small chat.
- **The folders the small chat adds.** Where its mode asks the user first, the dock names every folder
  of the call of `add_folders`, in full, under the path of the folder that holds it, so that two clones
  of one name are told apart (`PermissionPrompt`); it names the task too when it is another than that of
  the page. A long list scrolls above its answers, which never leave the view.
- **The folders of the tasks join the Dossiers view.** Nothing tells the app that a folder comes from an
  agent, and in some modes it sees no request: so it follows the folders the tasks touch, on the machine
  that holds them (`FolderKeeper.followTasks`). The top of a repository joins the list of the user
  unless they removed it itself, whatever wider folder of the list, or removed, holds it. A place inside
  a repository, as `apps/mac`, which agents name, stays out when that repository, or a folder of it
  around the place, is in the list, removed or named by a task. A folder outside git, or in a linked
  worktree, stays out when any folder around it is: the clone is what counts. Only the machine tells a
  repository without a remote from a folder outside git, so it is asked before either joins, and one
  gone from the disk never does. The request plays no part: the service may leave out a folder the user
  accepted.
- **The agents of an execution are one row** of the lists of the chats (`ExecutionRow`): the name of the
  task, how many of its sub-tasks are done, and what its agents have to say together, a question first. A
  click opens the chat of the one that drives it and lists them all under a line back
  (`ExecutionLevels`): the driver, the agents of the sub-tasks in their order, the reviewers. Each view of
  the sidebar keeps the one opened in it. A chat the user opened from a task is a row of its own, and so is
  the one chat that does the sub-tasks alone; a session of a group of chats shows in its group.
- **A chat of a task is an ordinary session.** Its sidebar and its inspector know nothing of the task:
  never add a panel, a banner nor a header to it. "New chat" opens it before its session exists
  (`Navigation.newSessionTask`), on the machine that holds the task alone and in its first folder: the
  name of the task as its title, which it keeps until its agent names it, the composer at the bottom,
  the inspector empty beside it, so that its first message moves nothing else. The navigation forgets
  the task once the message is sent or another place opens, ⌘N included.
- **"Add a brief…"** opens the same chat, whose agent speaks first (`Navigation.startIntention`): it is
  sent as it shows, on the last stage of the movement of a new session, with the name of the task and
  the line of the activity running alone, so that nothing moves as its session arrives, then as the
  message of the service that starts its agent opens the conversation. The press gives the command its identifier,
  kept until the service answers: a second press asks for the same session. A refusal is told on the
  page of the task, where the user is back (`Navigation.refuseStart`), unless they opened another place
  meanwhile: the page tells it once it shows.
- **What the app says at its top** (`TaskOpening`): the task, the folders it touches, then what the
  user wants to do. It is the first row of the conversation of every `CHAT` session whose task the app
  knows, once its first message is loaded (`TranscriptRow.opening`), and of no other session, nor of the
  one whose agent speaks first, which opens on the message of the service. The app
  writes it: it goes neither to the service nor to the agent, costs nothing, and never says that the
  agent read anything. It is no message: a selection, a copy, the search, the rewind and the
  notifications leave it out, and VoiceOver reads it.
- **Its line in the lists** shows the task and what it belongs to where the folder stands
  (`TaskLookup`), also in the list of a folder. The name of the task is left out when the chat has it
  as its title, which leaves the space for a task at the top. A task not read yet, or gone, leaves the
  folder.
- **A message another agent or the service sent** (`UserMessage.sender`) shows as a message between
  agents (`TranscriptRow.received`), signed by its sender, whose name opens its session while the app
  holds it. It is never a message of the user: the rewind leaves it out, and it can be neither edited nor
  taken back while it waits in the queue.
- **The small chat** (`PANEL`) is the last column of the window, beside the page of a task and nowhere
  else (`Navigation.sideColumn`). The button of the inspector and ⌥⌘I hide it, a choice of its own. Its
  first message creates its session, in the first folder of the task, else the home folder, never in a
  worksite. `Store.smallChatID(of:)` finds it; `Store.sessions()` leaves it out, and with it every
  list, the steps of ⌘↑ and ⌘↓ and the groups; the search and the notifications leave it out too. It
  leaves the keys to the page until the user writes in it, so that Escape goes back.
  Its title says what it is for, "Edit the task" (`TaskChatTitle`), before the first message as after,
  never the title of its session, and no text explains it. Its width is its own, never the one of the
  inspector: 460 points until the user drags its edge, 320 at least. It gives way before the page, which
  keeps the minimum of a chat, and hides in a window that cannot hold it, its button widening the window
  (docs/conventions/swift-style.md). The messages of the user may take its whole width, there alone.
- **The buttons of a task** are decided by `TaskActions`: an execution starts while a direct sub-task
  is to do, none of them holds sub-tasks and none runs. Its settings go through `Store.prepare`, as
  those of a new session. The page says in words why the service refused one. The service titles the
  chat that drives an execution in English, shown in the language of the user until they rename it
  (`shownTitle`).
- **The brief** opens on a page of its own, read only while it shows (`TaskBoard.show`). A proof is
  an artefact the page knows; one it does not shows no chip. The pull requests are those of the task
  and of the tasks under it, each address once.
