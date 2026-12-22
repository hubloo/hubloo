# Architecture

## The pieces

- **The service** (`apps/hubloo`, Go): runs on each machine, holds all the state of that machine in
  its own database, drives the agent sessions and serves the app. One binary: `hubloo serve` and the
  command line.
- **The runner** (`apps/runner`, TypeScript compiled by Bun): one process per agent session, started
  by the service, driving the agent through the official Claude Agent SDK. It talks to the service
  in length-prefixed frames on stdin and stdout. The service kills its process group once it
  exits. When the runner crashes or is killed, does not stop in time, or says a signal killed its
  agent, the service also kills what the runner started that left the group, such as a command
  Claude Code runs in a session of its own, which Claude Code stops as it exits but not when it is
  killed; the service records those processes every two seconds and once more as it kills. A
  runner that exits as asked leaves them to its agent.
- **The app** (`apps/mac`, SwiftUI): displays and commands, nothing more. It keeps a local cache so
  it never opens empty, and nothing else: the truth lives in the services.

## The rule of abstraction

Everything that touches the outside goes through an interface named in our own vocabulary, with
implementations behind it.

- The domain packages (`internal/session`, `internal/event`, …) define their interfaces and know no
  technology.
- The implementations live in sub-packages named after their technology (`…/sqlite`,
  `…/claudecode`, `…/unixsocket`); Fx picks the one to wire at start.
- Each interface has a contract test suite that every implementation passes.

| Concept     | Role                                              | Today                     | Later             |
| ----------- | ------------------------------------------------- | ------------------------- | ----------------- |
| Machine     | the identity of a service; the machines of an app | this Mac                  | remote machines   |
| User        | the owner of everything                           | one user                  | several           |
| Session     | a generic conversation with a `kind`              | `claude_code`             | `codex`, …        |
| Executor    | runs an agent                                     | Claude Code (the runner)  | others            |
| Environment | the variables an agent runs with                  | the login shell           | —                 |
| Workspace   | the git state of the folder a session works in    | a local folder            | —                 |
| Worksite    | the folder the agent of a session works in        | its folder, or Colony     | —                 |
| Project     | groups workspaces, by git remote                  | per machine               | —                 |
| Folder      | a folder of the user, its path on each machine    | the settings iCloud syncs | —                 |
| Transport   | how a client reaches a service                    | Unix socket               | network with TLS  |
| Event       | what happens, durable or live                     | SQLite + memory           | a bus             |
| Repository  | the storage of a domain                           | SQLite                    | PostgreSQL        |
| Connector   | an outside service and its capabilities           | GitHub                    | GitLab, Linear, … |
| Tool        | a program of the machine the service relies on    | Colony, Remember          | others            |
| Module      | a block of information about a session            | built in                  | installable       |
| Card        | a block of native content the agent shows         | the 19 kinds of cards     | installable kinds |
| Task        | something to do, cut into sub-tasks, in a space   | the tasks of this Mac     | shared spaces     |
| AgentTools  | the tools the agent may call                      | complete, title, cards    | installable tools |

A card is declared once in proto, built once in Go and drawn once in Swift; docs/cards.md says how
an element is added.

Every query is scoped to a user, even while there is only one (persistence.md names the one query
made for a user that reads across users).
