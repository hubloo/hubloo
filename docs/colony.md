# Colony

[Colony](https://github.com/hubloo/colony) organizes the coding agents of a Mac: each agent works in
an environment of its own (a worktree of one shared clone, its installs ready), and the installs,
builds and tests of every agent go through one queue sized to the Mac. Hubloo uses it when it is
installed, and works exactly as without it otherwise.

## Worksites

Hubloo knows Colony through one concept of its own, the worksite (`internal/worksite`): the folder
the agent of a session works in. A provider gives sites, each in a sub-package named after its
technology:

| Provider | The site of a session                                                   |
| -------- | ----------------------------------------------------------------------- |
| `folder` | the folder its user chose, as Hubloo always did; it serves every folder |
| `colony` | an environment of Colony, for a git repository with a `colony.yaml`     |

The `Sites` of the service give a new session the site of the first provider that serves its
folder, else the folder itself, unless its user chose where it works (below). A provider that should have served the folder and failed leaves the
session in its folder, and the session is told why (`Placed.Declined`); one that does not serve it
(`WORKSITE_NOT_SERVED`) says nothing. A site given again, branched for a duplicate or a fork, or let go
goes through the provider that gave it; when that provider is gone or fails, the session works in
its folder.

## Finding Colony

Colony is a tool of the machine (tools.md): the one detection below tells the provider whether to
serve folders, `hubloo doctor` whether Colony is used, and Settings › Machines its version, or what
keeps the service from using it.

The provider looks for `colony` in the `PATH` of the agents, the environment of the login shell of
the user (`internal/userenv`, config.md), then where `go install` puts it: `$GOBIN`, the `bin` of
each folder of `$GOPATH`, `~/go/bin`. It asks the colony it finds for its version through the client
of Colony, which starts the service of Colony when nothing answers, and uses it only when it serves
the API `v1` and gives environments.

- A colony found usable is asked again only once its executable changes (its path or its stamp:
  size, time, inode), as an update of Colony does.
- A colony found unusable (its service does not answer, or serves another API) is looked at again a
  minute later, or as soon as its executable changes: each look may start its service.
- A call that says the service went away or changed its API makes the next one look again.
- `colony agents` is read with the version: what it prints goes to the agents working in its
  environments, after their own instructions.

`hubloo doctor` says, from the shell it runs in, whether Colony is used, and why not:

```
✓ colony   v0.1.0 at /Users/you/go/bin/colony, in use
- colony   not used: colony is neither in the PATH nor where go install puts it (go install github.com/hubloo/colony@latest)
- colony   at /Users/you/go/bin/colony, not used: colony v0.9.0 serves the API v2, and hubloo speaks v1: update the older of the two
- colony   at /Users/you/go/bin/colony, not used: colony v0.1.0 gives no environments yet: update it
```

A colony not used fails no check: the sessions work in their folders.

The client is the public Go client of Colony (`github.com/hubloo/colony/pkg/client`), on the root
the `COLONY_ROOT` of the environment of the agents names, else `~/.colony`. A service of Colony older
than its environments, which does not serve `/v1/environments`, gives none: `hubloo doctor` says so, the settings show it
too old (`TOOL_OUTDATED`), and every session works in its folder. Only the stable code of a refusal
of the service is kept (`ENV_NOT_FOUND`, `NO_COLONY_FILE`, `UNPUSHED_WORK`…, any other as
`COLONY_REFUSED`), never its sentence, which may name an origin with its credentials.

## The environment of a session

The `colony` provider serves a folder that lies in a git repository with a `colony.yaml` at its root,
once Colony is found usable. A folder without the file is not served, and Colony is not even looked
for; without a usable Colony, no folder is served, whatever it holds, and nothing is said: the
session works in its folder exactly as without Colony. For a folder it serves:

1. It gives Colony the URL of `origin` as the configuration of the repository writes it: Colony
   clones from the origin, never from the folder of the user, which it neither reads nor writes. The
   first clone takes as long as it takes. The URL may carry credentials: it is never logged, stored
   nor shown.
2. It asks for an environment named after the session (`ses-…`, lowercase letters, digits and
   dashes, at most 63 characters), on a new branch Colony names after it (`colony/<environment>`)
   from the default branch of the origin. The agent sees neither the branch the folder of the user is on nor its commits not
   pushed.
3. The agent works in the worktree of the environment, in the same folder of the repository as the
   one the user chose when the worktree has it, else at its root.

Hubloo decides from the `colony.yaml` of the folder of the user; Colony reads the one of the default
branch of the origin. When the origin has none yet (`NO_COLONY_FILE`), or the repository has no
origin (`NO_ORIGIN`), the provider, Colony being usable, declines: the session works in its folder,
and the conversation says why.

- **Given again**, as the agent of a session starts once more: the environment while it is there;
  else made again on its branch as the origin has it; else, the branch gone too (merged and
  deleted), made anew from the default branch, which the session is told (`Site.Renewed`).
- **Branched**, for a duplicate or a fork: a new environment on a branch of its own from the last
  commit of the environment of the source, its commits not pushed included (they are in the clone
  the environments share; its changes not committed are not taken); from the branch of the source as
  the origin has it when its environment is gone; from the default branch when the origin lacks that
  branch too, which the session is told.
- **Let go**, once the session is archived or deleted: the environment is removed, and the branch
  the agent left it on kept for a later start. Colony refuses while the environment holds commits
  not pushed (`UNPUSHED_WORK`) or changes not committed (`UNCOMMITTED_WORK`): the environment is
  kept, unless the user discards it.

## Choosing the worksite of a new session

The window of a new session shows, after its machine and its folder, where its agent will work,
once the machine tells that a provider would serve the folder: `New branch` for a worksite, the
current branch of the folder (`feat/login`, `This folder` on a detached HEAD) for the folder itself.
Its menu lists each worksite offered, then the folder, each named as the line names it and nothing
more, so that it stays narrow. The first worksite is chosen, again at each new session and at each
change of machine or folder. Without an offer, nothing shows and nothing changes.

- The app asks `GET /v1/folders/inspect?path=…&worksites=true`: the answer tells the current branch
  of the folder (`branch`) and the worksites the providers would prepare (`worksites`, the default
  first): the provider, its title (`Colony`, a name the app does not translate) and the branch the
  worksite would start from (`base`, the default branch of the origin as the folder knows it, empty
  when unknown). The route names no tool: a provider added later shows in the same place. Without
  `worksites=true`, as each new chat inspects its folder, no provider is asked.
- A provider tells what it would prepare (`Provider.Offer`) through the checks its `Open` runs
  before it asks for anything: Colony offers an environment for a folder in a git repository with a
  `colony.yaml` at its root and an origin, once Colony is usable, and adds no repository nor
  environment to answer. Its own refusals (`NO_COLONY_FILE`) stay what the conversation tells.
- `Sites.Offers` asks the providers in parallel and waits 10 seconds for each: one that fails or is
  late is left out, but its look ends, within a minute, and Colony remembers it, so that the next
  ask answers at once. The app does not ask again on its own.
- The choice lasts in the settings of the session (`SessionSettings.worksite`): absent, the first
  provider that serves the folder prepares the worksite, as without a choice; empty, the agent works
  in the folder; the name of a provider, that provider alone. A provider chosen that no longer
  serves the folder leaves the session in its folder without a word; one that fails, saying why. The
  choice is read the first time the session is given a worksite; a duplicate or a fork copies it
  with the settings, and a copy of a session in a worksite still branches it.

## Sessions in a worksite

The session service (`internal/sessionservice`) asks the `Sites` for the folder of each agent it
starts, and keeps on the session where it works (`Session.worksite`, proto/hubloo/v1/session.proto):
the provider, the name, the repository, the folder and the branch. `cwd` stays the folder the user
chose, which the session is listed under; the app is told both.

- **A new session** is given its worksite behind the answer that created it, before its agent
  starts: it stays starting meanwhile, for as long as a first clone takes (at most 30 minutes). A
  message sent meanwhile waits for the worksite as long as its request lets it, then fails
  (`EXECUTOR_UNAVAILABLE`), the app sending it again; a deletion, an archive or a stop cuts the
  preparation short: the agent does not start, and the first message stays in the conversation.
  When the provider meant to serve its folder fails, the agent works in the folder and the
  conversation says so with a notice (`NOTICE_KIND_WORKSITE_DECLINED`) carrying the stable code of
  the failure, never its text, which may name a folder or an origin with its credentials; the
  provider is not asked again for that session until the service restarts. A session whose agent
  started before, as an imported one, keeps its folder.
- **Each start of its agent** gives the worksite again. A worksite made anew says so
  (`NOTICE_KIND_WORKSITE_RENEWED`). One that cannot be given again is used as it was left while its
  folder is there, which the conversation says (`NOTICE_KIND_WORKSITE_DECLINED`); otherwise the
  start fails (`NOTICE_KIND_WORKSITE_UNAVAILABLE`): the agent of a session never moves into the
  checkout of the user, which is not the one it worked in.
- **The agent** works in the folder of the worksite (`Spec.Cwd`), is told what Colony tells agents
  after its own instructions (`Spec.SystemPromptAppend`), and its executor is given the worksite
  (`Spec.Worksite`), to plug into its agent what the provider asks of agents: the executor of
  Claude Code gives the runner the name of the environment in `HUBLOO_COLONY_ENVIRONMENT`, over the
  variables of the settings of the session, for the guard of Colony.
- **The inspector** follows the git state of the folder of the worksite, then of wherever the agent
  moves, and shows the worksite in a block of its own (below). The session service tells it the
  worksite each time the session keeps another one: given again, made anew or let go.
- **An archive** lets the worksite go behind its answer, the lock of the session held so that no
  agent starts in it meanwhile. One let go is marked `released`, its branch the one the agent left
  it on, and the next start makes it again on that branch. One holding work not pushed or not
  committed is kept, its reason in `kept` (`UNPUSHED_WORK`, `UNCOMMITTED_WORK`), and the inspector
  follows the archived session again to say so, and to offer to discard it (below).
- **A deletion** lets the worksite go too, once the agent of the session has stopped: never under an
  agent still working in it. One holding work stays with Colony, which keeps it until it is removed
  there (`colony env rm --discard`): the session that would say so is gone.
- **The sessions of an execution** of a task are given their worksites by the task (docs/tasks.md): the
  orchestrator one per project, each agent of a sub-task one branched from it, a reviewer the one its
  pull request comes from. A worksite another session not archived holds stays when one lets it go.
- **A duplicate or a fork** of a session in a worksite gets a worksite of its own at once, from the
  branch of its source as far as the provider can reach it; when that is not the last commit of the
  source, the conversation of the copy says so (`NOTICE_KIND_WORKSITE_FROM_ORIGIN`): what the source
  did not push is not in it. The conversation of a fork goes on in the folder of its worksite: the
  executor finds it where the source recorded it and links it there, as for any fork whose folder
  changes. A copy of a session in its folder is given its site as its agent first starts, as a new
  session.
- **A rewind** keeps the worksite.

Every session of a machine, whoever its user, uses the Colony of the machine: they all run under the
same account of the Mac.

## The block of the worksite

The inspector shows, right under Git, a block titled after the provider of the worksite of the
session (`Colony`), computed by `internal/module/builtin/worksite.go`:

- the environment and its branch;
- each command the queue of the machine runs for the environment, the time since it started once
  Hubloo saw it start, then each one that waits, with its place among every command that waits on
  the machine (`#2`), folded past five rows;
- the processes and the devices of the environment, which Colony does not report yet;
- for a worksite the session let go and Colony kept, why (`Gardé : commits non poussés`,
  `Gardé : modifications non commitées`), and a button, `Supprimer quand même`, which asks before it
  removes the environment and the work it keeps.

A worksite let go, and not kept, shows nothing.

## The activity of the environments

What runs in the environments is the activity of the provider (`worksite.Activity`), in the
vocabulary of Hubloo. Colony is given to Fx once, as a provider of the `Sites` and as the activity,
so that both share one detection of Colony.

- The inspector watches the environment of each session it follows while the session holds it, or
  kept it; it lets it go as it stops following the session, or once the worksite is let go. Only
  the environments watched are followed: while none is, nothing reaches Colony, and nothing starts
  its service.
- While one is, and Colony is found usable as the provider finds it, the activity subscribes to the
  events of its service (`GET /v1/events`, through the client): each `queue_snapshot` gives the whole
  queue of the machine, the runs of each environment and the places of those that wait; each
  `run_started`, when a run started. The service tells only what happens after the subscription:
  the runs under way as the activity subscribes show from the next change of the queue, without
  their time.
- A subscription that ends subscribes again, a second later when it had started, after a wait that
  doubles up to a minute while they fail. A subscriber dropped for falling behind keeps the queue;
  a service that went away loses it, and Colony is looked at again, which may start its service; a
  hello whose `started` changed tells that the service started again, and the queue is forgotten.
  Once nothing is watched, the events are left, and the queue forgotten.
- The inspector runs again the modules of the sessions of an environment whose runs changed, and
  of those only: each session belongs to one user, who hears only of their own sessions.
- The activity logs only codes, names of environments and counts: the errors of the client name
  the folders of the user.

## Discarding a worksite kept

`Supprimer quand même` runs the action `discard` of the block, which the inspector hands to the
session service (`Inspector.OnDiscard`). Holding the lock of the session, so that no agent starts
in it meanwhile, the service lets the worksite go with discard, which Colony removes with the work
it holds, marks it released, tells the inspector, which drops the block, and stops following an
archived session. A provider that fails leaves the worksite kept, and the action fails with
`WORKSITE_NOT_RELEASED` and the code of the provider, never its text. The action is offered only
while the worksite is kept: a worksite in use is never discarded. As the service starts, it follows
again every archived session whose worksite is kept, for the same block.

## The guard

Plugging the guard of Colony into an agent is the business of each executor, with the means of its
agent. For Claude Code, the runner (`apps/runner/src/guard.ts`) reads `HUBLOO_COLONY_ENVIRONMENT`
in the environment of its agent and, when it is set, adds a `PreToolUse` hook on `Bash` and `Monitor`
that passes each command, as one argument, to `colony guard --json --`, run in the folder the command
runs in, with the environment of the agent, for 10 seconds at most, as `colony hooks install` gives
it:

- a command the guard refuses is denied with its message, which says what to run through Colony
  instead; an allowed command, a `Monitor` that watches a WebSocket and runs no command, or another
  tool, gets no decision: the permissions of Claude Code apply as without the hook;
- a guard that does not answer, in time or at all, or answers no verdict, denies the command: the
  guard fails closed.
