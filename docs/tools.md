# Tools

A tool is a program of the machine the service relies on beside its own, such as Colony
(colony.md). It lives with the domain that uses it; `internal/tool` lists them all, so that
`hubloo doctor` and the apps say the same thing about each.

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

The problems are those of every tool, in the vocabulary of Hubloo, never of one technology:

| Problem             | The tool installed                              |
| ------------------- | ----------------------------------------------- |
| `TOOL_UNREACHABLE`  | does not answer, and cannot be started          |
| `TOOL_INCOMPATIBLE` | speaks no version of its API the service speaks |
| `TOOL_OUTDATED`     | is too old for what the service needs of it     |

A tool not installed has no problem: it is simply not there.

## The list

`tool.Tools` asks every tool at once, so that a slow one delays no other, and answers them by name. Its caller bounds the time: looking for a tool may start its service, which takes seconds; a
tool that does not answer in time says `TOOL_UNREACHABLE`.

- **`hubloo doctor`** prints a line per tool, from the shell it runs in: `✓` and where it is when
  the service uses it, `-` and why not otherwise. A tool not used fails no check.
- **`GET /v1/machine/tools`** (`MachineService.ListTools`) answers the tools installed alone, each
  with its name, its title, its version and its problem, within ten seconds, to any user the
  machine identifies: the tools are the machine's. Neither the path nor the reason leaves the
  service: they may name folders of the user.
- **Settings › Machines** reads the route of each machine the app reaches as the page shows, and
  shows a row per tool under the machine: its title, its version, and a done mark, or a warning and
  what to do about its problem. A problem the app does not know yet reads as a tool that cannot be
  used. A service older than the route shows none.

## Adding a tool

1. Implement `tool.Tool` in the package of the domain that uses the tool, giving it a `Name`, a
   `Title`, and one of the problems above when the service cannot use it: a new problem is added
   here, to the constants of `internal/tool`, and to `ToolRow.advice` in the app.
2. Give it to the group of the Tools from its module: `tool.AsTool(constructor)`. When the domain
   already has the value under another role, as Colony is a provider of worksites, give the same
   value, so that both share one detection.
3. Add it to the tools `hubloo doctor` builds (`localTools`), which look for them from its shell.
