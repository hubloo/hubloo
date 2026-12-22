# Tasks

A task is something to do, cut into sub-tasks as deep as it needs. Every task is the same, whatever
its depth; one without a parent belongs to a space. The tasks are those of the service of this Mac,
for the user of the app: nothing is shared, and no other machine holds them.

## The pieces

| Piece                    | Role                                                                           |
| ------------------------ | ------------------------------------------------------------------------------ |
| `internal/task`          | the interfaces and the rules: how a task follows its sub-tasks, what may wait  |
| `internal/task/sqlite`   | the spaces, the tasks and what they hold, in the database of the service       |
| `internal/task/osfs`     | the files of the artefacts, in `artefacts/` of the data directory              |
| `internal/taskservice`   | the commands, in units of work with the event that announces them              |
| `internal/api/tasks.go`  | the routes of `TaskService` (`proto/hubloo/v1/task.proto`)                     |
| `swift/Kit/…/Tasks`      | `TaskBoard`, what the app holds of the tasks, and its commands                 |
| `swift/Features/…/Tasks` | the screens; `TaskNavigation` (`FeatureCore`) says which one shows             |

## The rules

- **Status.** To do, in progress, blocked, to review, done. The user sets it at any time. As a direct
  sub-task changes status, comes or goes, its parent takes the first that applies: blocked when one
  is, in progress when one is, to review when all are done; one that was to review or done goes back
  to in progress when a sub-task is to review, else to do; any other keeps its status
  (`task.Follow`). The parents follow in turn. A status set by hand holds until then.
- **Approving** a task to review sets it done, and with it the tasks under it that are to review.
- **Waiting.** A task may wait for its siblings and for those of the tasks above it, never for one
  that cannot be done before it: the service says which (`Task.can_wait_for_ids`), and the app offers
  those alone. A wait ends once the other task is done.
- **Folders.** A sub-task that holds none has one folder at most; any other task has several, and the
  app adds those of the tasks under it. A folder is kept as the app knew it, by its path on this Mac.
- **Order.** A new task comes first in its space, a new sub-task last in its parent; a drag in the
  sidebar moves it.
- **Deleting** is for good: the rows go at once with everything under them, and no event ever held
  their content.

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

## The screens

- The switch under the name of the app goes between the chats and the tasks. While the tasks show, no
  session does: each may notify, and the inspector hides. Opening a chat, a new session or the search
  goes back to the chats.
- The sidebar lists the spaces, or the sub-tasks of one task under a line back, one level at a time.
  It follows the page (`TaskNavigation.level(in:)`): a task without sub-tasks leaves it as it is.
- The board of a space has a column per status. A card dropped on another column takes its status.
- The page of a task is edited where it stands (`EditableText`): Return or leaving the field keeps
  the text, Escape gives it up. A menu entry is a label alone, and no text explains the page.
- Escape goes back: to where a card or the path was followed from, else to the place above.
- The first space, "Personal", is made once per Mac (`NewWork.firstSpace`).
