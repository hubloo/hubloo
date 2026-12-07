# Tools

A tool is a program of the machine the service relies on beside its own, such as Colony
(colony.md) or Remember (remember.md). It lives with the domain that uses it; `internal/tool` lists
them all, so that `hubloo doctor` and the apps say the same thing about each.

## What a tool tells

Each tool implements `tool.Tool`: `Status` says what it is on the machine now, looking for it
again when it may have appeared or changed since the last time.

| Field       | Says                                                                          |
| ----------- | ----------------------------------------------------------------------------- |
| `Name`      | its stable name, lowercase: `colony`                                          |
| `Title`     | its name as people read it: `Colony`                                          |
| `Installed` | whether it was found on the machine                                           |
| `Version`   | its version; empty when unknown                                               |
| `Path`      | its executable; empty when none was found                                     |
| `Problem`   | the stable code of why the service cannot use it now; empty when it can       |
| `Reason`    | why the service does not use it, in a sentence: for the doctor, never the app |
| `Account`   | for a tool per user, where it keeps the work of the asking user (below)       |

The problems are those of every tool, in the vocabulary of Hubloo, never of one technology:

| Problem             | The tool installed                                                 |
| ------------------- | ------------------------------------------------------------------ |
| `TOOL_UNREACHABLE`  | does not answer, and cannot be started                             |
| `TOOL_INCOMPATIBLE` | speaks no version of its API the service speaks                    |
| `TOOL_OUTDATED`     | is too old for what the service needs of it                        |
| `TOOL_NOT_JOINED`   | is per user, and the asking user has not joined it on this machine |

A tool not installed has no problem: it is simply not there.

## Tools per user

A tool may be per user, as Remember: each user of the machine joins it to a server of their own, and
it keeps the work of each apart. Its `Status` answers for the user the context carries
(`identity.WithUser`), and for nobody when it carries none, but in `hubloo doctor`, which looks at
the tool of the user of its shell; its `Account` tells where it keeps their work, once they joined it: the address of
its server and the name it knows them by. It implements `tool.Joiner`: its `Name`, and `Join`, which
joins a user to its server with the pairing code the server printed and answers the tool as that user
now sees it. A code is a secret: never logged, stored, nor quoted in an error; a refusal carries the
stable code of the tool alone (`tool.RefusedError`).

## The list

`tool.Tools` asks every tool at once, so that a slow one delays no other, and answers them by name. Its caller bounds the time: looking for a tool may start its service, which takes seconds; a
tool that does not answer in time says `TOOL_UNREACHABLE`.

- **`hubloo doctor`** prints a line per tool, from the shell it runs in: `✓` and where it is when
  the service uses it, `-` and why not otherwise. A tool not used fails no check.
- **`GET /v1/machine/tools`** (`MachineService.ListTools`) answers the tools installed alone, each
  with its name, its title, its version and its problem, within ten seconds, to any user the
  machine identifies: the tools are the machine's, but a tool per user answers for the user of the
  request, with its account. Neither the path nor the reason leaves the service: they may name
  folders of the user.
- **`POST /v1/machine/tools/{name}/join`** (`MachineService.JoinTool`) joins the user of the request
  to the server of a tool per user, with the code sealed for the service (remote.md, sealed
  secrets), and answers the tool as they now see it; remember.md has its errors.
- **Settings › Machines** reads the route of each machine the app reaches as the page shows, and
  shows a row per tool under the machine: its title, its version, and a done mark, or a warning and
  what to do about its problem. A problem the app does not know yet reads as a tool that cannot be
  used. A service older than the route shows none. The row of a tool per user says, while the tool
  is used, the name its server knows the user by on the host of that server (`Tool.account`, the
  whole address under the pointer); when that server does not answer (`TOOL_UNREACHABLE`) or speaks
  another version (`TOOL_INCOMPATIBLE`), the advice names it. Not joined (`TOOL_NOT_JOINED`), it
  offers "Join…" in place of the warning: a sheet where the user pastes the code its server printed,
  alone or with the `remember join` command around it (the app keeps the `remember1:` code of
  Remember out of it), sealed for `JoinTool` as the secrets of the settings, which closes once the
  service answers the tool joined, its row then showing it, or says why not in plain words, a
  problem of the tool on the machine sending the user to its doctor (`remember doctor`). The app
  waits a minute for a join, past the 45 seconds the service gives it, where any other request waits
  30 (`HTTPRequest.timeout`). A join the machine does not answer in time may have gone through: the
  sheet reads the tools of the machine again at once, Join held until they answer so that a second
  join does not spend the code, and closes when the tool now has an account. The app keeps the code
  nowhere.

## Adding a tool

1. Implement `tool.Tool` in the package of the domain that uses the tool, giving it a `Name`, a
   `Title`, and one of the problems above when the service cannot use it: a new problem is added
   here, to the constants of `internal/tool`, and to `ToolRow.advice` in the app. A tool per user
   implements `tool.Joiner` too.
2. Give it to the group of the Tools from its module: `tool.AsTool(constructor)`. When the domain
   already has the value under another role, as Colony is a provider of worksites, give the same
   value, so that both share one detection.
3. Add it to the tools `hubloo doctor` builds (`localTools`), which look for them from its shell.
