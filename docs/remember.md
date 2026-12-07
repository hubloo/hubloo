# Remember

[Remember](https://github.com/hubloo/remember) is the server memory of coding agents: what the
agents of a person learn in one session, on one machine, the agents of that person find again in the
next, on any machine. Each person runs their own server of Remember, on a machine and at an address
they choose; each machine they work on runs `remember`, joined to that server. Hubloo uses it the
way it uses Colony (colony.md): installed once on a machine, then Hubloo does the rest with the
settings it already has. Without it, or for a user who has not joined it, every session runs exactly
as without Remember.

Hubloo never installs, configures nor runs the server of Remember, and never writes into the
`~/.claude` of the user: it plugs Remember into each session through the options it starts the agent
with.

## One memory per user

A machine serves several people (remote.md), and each has a memory of their own: each person has
their own client of Remember on each machine, their own home and their own pairing, and every
session goes to the memory of its own user. A session of one person never writes into the memory
of another.

`internal/remember` holds the command line of Remember as the service runs it, `remember.CLI`: it
finds `remember`, chooses the home of each user, and runs `remember` for one user at a time, in that
user's home, with the environment of the agents (config.md). The home is named by `REMEMBER_HOME`,
which every command of `remember` honours:

- **The default user**, the user of the socket and of the Mac, keeps the home `remember` keeps when
  `REMEMBER_HOME` is unset, `~/.remember`: the home a `remember join` run from a shell of the Mac
  fills. The service sets no `REMEMBER_HOME` for them, and leaves the one of the login shell, if any.
- **Any other person** has a home of their own in the data directory of the service,
  `remember/<user id>`, made as the service first runs `remember` for them, it and its folder
  private to the account of the service (`0700`), made private again when found otherwise.

A user removed keeps their home on the disk, as their conversations: Remember forgets the machine on
their server only when it is removed there.

## Finding Remember

Remember is a tool of the machine (tools.md), and a tool per user: its row in Settings › Machines,
and its line in `hubloo doctor`, are those of the asking user.

The service looks for `remember` as it looks for Colony: in the `PATH` of the agents, the
environment of the login shell of the user (`internal/userenv`), then where `go install` puts it:
`$GOBIN`, the `bin` of each folder of `$GOPATH`, `~/go/bin`, its links resolved. It looks again at
each ask: a `remember` installed or updated meanwhile is found without a restart.

Its state is what `remember status --json` prints, run in the home of the asking user, within 8
seconds; `remember` gives its server 3 seconds to answer, and says so when it does not. The status
is one JSON object, printed whatever the state of the home: the version of `remember`, whether the
home is paired, the address of the server and the name it knows the user by, whether it answers,
and its problem, if any. The tool tells:

| `remember status --json`                           | The tool                                                        |
| -------------------------------------------------- | --------------------------------------------------------------- |
| `paired`, no problem                               | used, its account: the server and the name of the user          |
| not `paired`, or `NOT_PAIRED`                      | `TOOL_NOT_JOINED`: the user has not joined it on this machine   |
| `UNREACHABLE`                                      | `TOOL_UNREACHABLE`, its account: the server does not answer     |
| `INCOMPATIBLE`                                     | `TOOL_INCOMPATIBLE`, its account: the server speaks another API |
| `CREDENTIALS_REFUSED`, or a problem not known yet  | used, its account: the sessions still go to the memory          |
| a failure to run, or a run past its time           | `TOOL_UNREACHABLE`                                              |
| no status, or an unknown flag, as an older one     | `TOOL_OUTDATED`                                                 |
| `remember` found neither in the `PATH` nor by Go   | not installed, and not listed                                   |

`hubloo doctor` says, from the shell it runs in, for the user of the Mac, whether Remember is used,
and why not:

```
✓ remember v0.2.0 at /Users/you/go/bin/remember, in use, for you at https://100.96.140.41:7444
- remember not used: remember is neither in the PATH nor where go install puts it (go install github.com/hubloo/remember@latest)
- remember at /Users/you/go/bin/remember, not used: this user has not joined a server of remember on this machine: join it from the settings of the app, or with remember join from a shell for the user of the Mac
- remember at /Users/you/go/bin/remember, not used: the server of remember at https://100.96.140.41:7444 does not answer
```

A Remember not used fails no check: the sessions run without it.

## Joining from the app

A person joins Remember on a machine once, with a pairing code that `remember pair` prints on their
server: the code carries the address of the server, which Hubloo never asks for. In Settings ›
Machines, the row of Remember of a machine the user has not joined it on (`TOOL_NOT_JOINED`) offers
to join it, and asks for the code, pasted. The app sends it to `POST /v1/machine/tools/remember/join`
(`MachineService.JoinTool`):

- The code is sealed for the sealing key of the service, as the secrets of the settings
  (remote.md, sealed secrets), with the info `"hubloo-tool-code-v1"`: `JoinToolRequest.sealed_code`
  is the seal of the UTF-8 text of the code. Only the socket takes the code in clear (`code`), for a
  service without keys; the network listener refuses it.
- The service opens it, and runs `remember join --name <the name of the machine>` in the home of the
  user, the code on its input, never on the command line, within 45 seconds. The name is the one the
  apps show for the machine; `remember` takes its host name when it cannot be read.
- It answers the tool as the user now sees it, its account among it.
- The code is never logged, stored, nor quoted in an answer or an error: of what `remember join`
  prints when it fails, the service keeps only the stable codes it knows, never its sentences, which
  may quote the code.

| Case                                        | Answer                                  |
| ------------------------------------------- | --------------------------------------- |
| the tool is unknown, or is not per user     | `404 TOOL_NOT_FOUND`                    |
| a code both sealed and in clear, or none    | `400 INVALID_ARGUMENT`                  |
| a seal that does not open, or holds no text | `400 INVALID_ARGUMENT`                  |
| a code in clear on the network listener     | `400 INVALID_ARGUMENT`                  |
| a code the server, or `remember`, refuses   | `400` with the code of Remember (below) |
| `remember` is not installed                 | `409 TOOL_NOT_INSTALLED`                |
| its server does not answer                  | `503 TOOL_UNREACHABLE`                  |
| a join past its time                        | `504 DEADLINE_EXCEEDED`                 |

The codes of a refusal are those of Remember: `PAIRING_REFUSED` (a code wrong, used or expired),
`INVALID_PAIRING_CODE` (a text that is no code), `RATE_LIMITED` (the server takes no more joins for
a minute), `INVALID_ARGUMENT` (the name of the machine refused), `UNSUPPORTED_MODE`, and
`JOIN_REFUSED` for a refusal that names none of them.

A join replaces the pairing the home held: joining again, to another server or with a new code, is
how a person moves their machine to another server.

## Each session

At each start of an agent whose user has joined Remember on the machine (`remember` found, its
status paired), the executor of Claude Code plugs Remember into the agent, with what
`remember plug claude-code --json` prints, run in the home of the user:

- the environment of the agent gets `REMEMBER_HOME` for a user other than the default one, which the
  hooks and the MCP server of Remember inherit, and the `env` of the plug, which turns the own memory
  of Claude Code off, over the "Auto memory" setting of the session;
- unless the plug says `present` (the user settings of Claude Code already hold the setup of
  Remember, whose hooks would run twice), its `hooks`, the `hooks` object of a settings.json of
  Claude Code, are laid into the settings the session gives its agent, beside those of the user,
  and its `mcp_servers` added to the MCP servers of the agent, beside the one of Hubloo, through the
  options of the SDK the runner starts the agent with: no file is written.

The hooks of Hubloo and the guard of Colony keep working beside them. A user who has not joined
Remember on the machine, or a machine without `remember`, runs the session exactly as before.

## The credentials

The server of Remember calls a model for the work of each person. It uses the credentials of the
person, when they gave some, else its own default. Hubloo gives them: at each start of an agent of a
user who joined Remember, the service gives the server of the user the Claude credentials the
session runs with, `ANTHROPIC_API_KEY` and `ANTHROPIC_BASE_URL` of its opened `SessionSettings.env`,
with `remember credentials set claude-code [--base-url <url>]`, the key on its input; or
`remember credentials remove claude-code` when the session carries no API key.

- It skips them when an HMAC, under the own key of the service, of what it last gave for that user
  on that machine is unchanged. The HMAC lives in memory: a restart gives them once again, and the
  server writes only what changed anyway.
- It never holds the start of the agent: a failure is logged by its stable code alone.
- The key is never logged, stored by Hubloo, nor put on a command line.
