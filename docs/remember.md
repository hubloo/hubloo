# Remember

[Remember](https://github.com/hubloo/remember) is the server memory of coding agents: what the
agents of a person learn in one session, on one machine, the agents of that person find again in the
next, on any machine. Each person runs their own server of Remember, on a machine and at an address
they choose; each machine they work on runs `remember`, joined to that server. Hubloo uses it the
way it uses Colony (colony.md): installed once on a machine, then found by Hubloo, which shows its
state, joins each user to their server from the app, and plugs it into each session of a user who
joined it. Without it, or for a user who has not joined it, every session runs as without Remember.

Hubloo never installs, configures nor runs the server of Remember, and never writes into the
`~/.claude` of the user: it plugs Remember into each session through the options it starts the agent
with.

## One memory per user

A machine serves several people (remote.md), and each has a memory of their own: each person has
their own client of Remember on each machine, their own home and their own pairing, so that the work
of one person never lands in the memory of another.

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

The service runs `remember` for the user a request acts for, or the user of a session whose agent
starts, and for nobody else but in two runs behind the starts (Each session): the warm of the
default user as the service starts, and, once `remember` is updated, the re-ask of each user it told
joined it who still exists, from their home alone (`remember status --json --local`, then
`remember plug`), never their server. A request that names no user runs it for nobody. Only `hubloo doctor`, run from a shell of the Mac,
looks at the remember of the user of that shell, the default user (`remember.NewForShell`).

A user removed keeps their home on the disk, as their conversations, which the service no longer
runs `remember` in nor touches: Remember forgets the machine on their server only when it is removed
there.

## Finding Remember

Remember is a tool of the machine (tools.md), and a tool per user: its row in Settings › Machines
is the one of the asking user, and the line of `hubloo doctor` the one of the user of the Mac.

The service looks for `remember` as it looks for Colony: in the `PATH` of the agents, the
environment of the login shell of the user (`internal/userenv`), then where `go install` puts it:
`$GOBIN`, the `bin` of each folder of `$GOPATH`, `~/go/bin`, its links resolved. It looks again at
each ask: a `remember` installed or updated meanwhile is found without a restart.

Its state is what `remember status --json` prints, run in the home of the asking user, within 8
seconds; `remember` gives its server 3 seconds to answer, and says so when it does not. The status
is one JSON object, printed whatever the state of the home: the version of `remember`, whether the
home is paired, the address of the server and the name it knows the user by, whether it answers,
and its problem, if any. The row of the tool and `hubloo doctor` show it; the start of a session
asks the local status alone, which never waits for the server (Each session). The tool tells:

| `remember status --json`                                   | The tool                                               |
| ---------------------------------------------------------- | ------------------------------------------------------ |
| `paired`, no problem                                       | used, its account: the server and the name of the user |
| `paired`, `CREDENTIALS_REFUSED`                            | used, its account                                      |
| not `paired`, or `NOT_PAIRED`                              | `TOOL_NOT_JOINED`                                      |
| `UNREACHABLE`                                              | `TOOL_UNREACHABLE`, its account                        |
| `INCOMPATIBLE`, or a problem the service does not know yet | `TOOL_INCOMPATIBLE`, its account                       |
| a home refused (`INVALID_HOME`, `KEY_EXPOSED`…)            | `TOOL_INCOMPATIBLE`                                    |
| no status, or an unknown flag, as an older `remember`      | `TOOL_OUTDATED`                                        |
| any other failure to run, or a run past its time           | `TOOL_UNREACHABLE`                                     |
| `remember` found neither in the `PATH` nor by Go           | not installed, and not listed                          |

`CREDENTIALS_REFUSED` holds the work the server does for the person, not the use of Remember. A
home refused is one `remember` will not use, for a problem of the machine its code names: the
reason the doctor shows says which, and the `remember status` that tells more from a shell. A
request that names no user gets `TOOL_NOT_JOINED`, without running `remember`.

`hubloo doctor` says, from the shell it runs in, for the user of the Mac, whether Remember is used,
and why not:

```
✓ remember v0.2.0 at /Users/you/go/bin/remember, in use, for you at https://100.96.140.41:7444
- remember not used: remember is neither in the PATH nor where go install puts it (go install github.com/hubloo/remember@latest)
- remember at /Users/you/go/bin/remember, not used: this user has not joined a server of remember on this machine: join it from the settings of the app, or with remember join from a shell for the user of the Mac
- remember at /Users/you/go/bin/remember, not used: the server of remember at https://100.96.140.41:7444 does not answer
- remember at /Users/you/go/bin/remember, not used: remember refuses its home for this user (INVALID_HOME): remember status tells why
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
  service without keys; the network listener refuses it. Either way, a code that is not UTF-8, or
  holds nothing but white space, is refused.
- The service opens it, and runs `remember join --name <the name of the machine>` in the home of the
  user, the code on its input, never on the command line, within 45 seconds. The name is the one the
  apps show for the machine; `remember` takes its host name when it cannot be read. The joins of a
  user run one at a time: a second waits for the first while its request lets it.
- It answers the tool as the user now sees it, its account among it.
- The code is never logged, stored, nor quoted in an answer or an error: of what `remember join`
  prints when it fails, the service keeps only the stable codes it knows, never its sentences, which
  may quote the code.

| Case                                                                  | Answer                             |
| --------------------------------------------------------------------- | ---------------------------------- |
| the tool is unknown, or is not per user                               | `404 TOOL_NOT_FOUND`               |
| a code both sealed and in clear, or none                              | `400 INVALID_ARGUMENT`             |
| a seal that does not open; a code not UTF-8, or blank                 | `400 INVALID_ARGUMENT`             |
| a code in clear on the network listener                               | `400 INVALID_ARGUMENT`             |
| a code the server, or `remember`, refuses                             | `400` with the code of the refusal |
| `remember` is not installed                                           | `409 TOOL_NOT_INSTALLED`           |
| `remember` knows no flag the service gives it, as an older one        | `409 TOOL_OUTDATED`                |
| the server serves no API `remember` speaks (`INCOMPATIBLE_API`)       | `409 TOOL_INCOMPATIBLE`            |
| a problem of the machine (`INVALID_HOME`, `KEY_EXPOSED`…)             | `409` with the code of `remember`  |
| its server does not answer                                            | `503 TOOL_UNREACHABLE`             |
| a join past its time, or one that waited for another past its request | `504 DEADLINE_EXCEEDED`            |
| any other failure                                                     | `500 INTERNAL`                     |

The codes of a refusal are those of Remember, `PAIRING_REFUSED` (a code wrong, used or expired),
`INVALID_PAIRING_CODE` (a text that is no code), `RATE_LIMITED` (the server takes no more joins for
a minute) and `UNSUPPORTED_MODE`, then `JOIN_NAME_REFUSED` for the name of the machine refused, and
`JOIN_REFUSED` for a refusal that names none of them. The problems of the machine are those of
Remember too: `INVALID_HOME`, `INVALID_KEY`, `KEY_EXPOSED`, `INVALID_PAIRING`, `PAIRING_EXPOSED`
and `FOREIGN_SERVER`.

A join replaces the pairing the home held: joining again, to another server or with a new code, is
how a person moves their machine to another server.

## Each session

The executor of Claude Code asks `remember.Plugger` what to plug into each agent it starts, and the
runner lays it into the options of the SDK it starts the agent with: no file is written.

- **Another user's home, always.** The agent of a user other than the default one gets their
  `REMEMBER_HOME`, made as their first agent starts if need be, whether they joined Remember or not,
  `remember` found or not, the agents aside included. A Hubloo session loads the settings files of
  the machine as Claude Code does in a terminal (the runner leaves the `settingSources` of the SDK
  to their default, all of them): when the user settings of the Mac account already hold the hooks
  of Remember, they run in the sessions of every person, and without their own home they would
  write into `~/.remember`, the memory of the user of the Mac. A home without a pairing makes those
  hooks do nothing.
- **No home, Remember off.** The agent of a user whose home the service cannot find (a user it
  cannot name a folder after, the default user unknown, a home it cannot make) gets
  `REMEMBER_HOME=unavailable` and `REMEMBER_INTERNAL=1`, logged with the code `REMEMBER_NO_HOME`:
  `remember` refuses a home that is not an absolute path, and the hooks and the MCP server of
  Remember do nothing under `REMEMBER_INTERNAL`, so the session writes into no memory.
- **A user who joined.** At each start of the agent of a session whose user has joined Remember on
  the machine (`remember` found, its local status paired), the executor plugs in what
  `remember plug claude-code --json` prints, run in the home of the user, with the
  `CLAUDE_CONFIG_DIR` of the session when it has one, where the plug reads the settings of the user:
  - the `env` of the plug, which turns the own memory of Claude Code off, over the variables of the
    session and its "Auto memory" setting, then `REMEMBER_HOME` over it, which the hooks and the MCP
    server of Remember inherit. The "Auto memory" setting of the app says so in a line under it: on
    the machines where Remember is plugged in, Remember keeps the memory instead;
  - unless the plug says `present` (the user settings of Claude Code already hold the setup of
    Remember, whose hooks would run twice), its `hooks`, the `hooks` object of a settings.json of
    Claude Code, and its `mcp_servers`, an `mcpServers` map of Claude Code. The runner gets them in
    `Start.plug`: it lays the hooks into the settings of the agent after the hooks of
    `claude_settings_json` at each event, both kept, sent in the initialize request as the settings
    of the user are, and gives the servers beside the one of the tools of Hubloo, which keeps its
    name.
    The runner refuses to start with hooks or servers that are not JSON objects, so the service
    refuses a plug that holds them, and the session runs without Remember.
  - A plug whose `min_claude_code` is newer than the claude of the session plugs nothing more than
    the home: the session runs without Remember, which the service logs with the code
    `CLAUDE_TOO_OLD`.
- **An agent aside**, which the service starts to answer a question about a session, given no
  message (its models, its commands), gets the home alone: Remember would take its start and its end
  for those of the session.
- **The hooks of Hubloo and the guard of Colony** are hooks of the SDK, and keep working beside the
  hooks of Remember, which are hooks of the settings. A user who has not joined Remember on the
  machine, or a machine without `remember`, runs the session as before, but for the home of another
  user.

A start never waits long for `remember`, and never for the server of the user:

- Whether the user joined is what `remember status --json --local` tells, run in their home within 5
  seconds: it reads the home alone and never calls the server. It prints the `version`, `paired`,
  `server`, `person`, `machine`, `queued` and `problem` of the full status, its problem only
  `NOT_PAIRED` or a home it cannot read, never `UNREACHABLE`, and leaves out what only the server
  tells (`answers`, `server_version`, `api`, `credentials`). A user whose home is paired, but for
  `NOT_PAIRED`, joined, whether their server answers or not: the hooks of Remember bear with a server
  out of reach, queueing what they send and giving the recap they kept. The row of the tool and
  `hubloo doctor` keep the full status, which asks the server.
- A `remember` older than `--local` refuses it with `unknown flag: --local`: a start then asks its
  full status, which waits for the server, and keeps, until the executable of `remember` changes,
  that it knows no `--local`, logged once with the code `REMEMBER_NO_LOCAL_STATUS`.
- A start finds `remember`, and runs its local status and its plug, in the environment of the agents
  known then (config.md), never waiting for the login shell to resolve it: the last one the shell
  gave, whatever its age, else the environment of the service with the folders of tools first.
- What `remember status` and `remember plug` told for a user who joined serves, per home and per
  folder of the settings of Claude Code, until the executable of `remember` changes (its path or its
  stamp, as an update does). Once a minute old, the next start asks again behind it, without
  waiting: a user who left is no longer plugged from the start after; a look that fails keeps what
  was told before, and a plug that fails keeps the plug the same `remember` told before.
- What it told for a user who has not joined is not kept: each start asks again, so that a user who
  joins is plugged from their next session.
- As the service starts, it asks behind what `remember` tells of the default user, as a start of
  theirs does, once the login shell resolved the environment of the agents, for the folder of
  settings of that environment. Then it looks at the executable of `remember` every minute and, once
  it changed, asks the new one again for each user it told joined it who still exists, from the
  local status alone, never their server: their next start finds what it told, and waits for
  nothing. A user removed is forgotten, their home left as it is; a new `remember` that knows no
  `--local` is asked nothing more, and the next start of each user asks it.
- A start waits 2 seconds at most for a look; past them, its session starts without Remember, and
  the look, which goes on, serves the next start. Starts that come together wait for the same look.
- The credentials go to the server behind the start, which never waits for them (below).
- A failure is logged by its stable code alone, never by what `remember` printed.

## The credentials

The server of Remember calls a model for the work of each person. It uses the credentials of the
person, when they gave some, else its own default. Hubloo gives them: at each start of the agent of
a session of a user who joined Remember (not an agent aside), the service gives the server of the
user the Claude credentials the session runs with, `ANTHROPIC_API_KEY` and `ANTHROPIC_BASE_URL` of
its opened `SessionSettings.env`, with `remember credentials set claude-code --json [--base-url
<url>]`, the key on its input; or `remember credentials remove claude-code` when the session carries
no API key, whatever its address.

- It skips them when an HMAC-SHA256 of what it last gave for that user is unchanged: under a key
  derived from the key of the service (HKDF-SHA256, the info `"hubloo-remember-credentials-v1"`),
  over the user, the server they joined and the name it knows them by (as `remember status` tells),
  the key and the address, each prefixed with its length. A user who joins another server, from the
  app or from a shell, gives it the credentials at their next start. The HMAC lives in memory, per
  user of the machine: a restart gives them once again, and the server writes only what changed
  anyway.
- It runs behind the start, which it never holds, within 30 seconds, one at a time per user: sessions
  starting together give them once. A failure is logged by its stable code alone, and the next start
  gives them again, but for a refusal that time does not mend: a `remember` too old for the command
  (`REMEMBER_OUTDATED`), a base URL refused (`BASE_URL_REFUSED`, `BASE_URL_IN_CLEAR`) or an empty key
  (`EMPTY_KEY`) count as given until the credentials, the account or the executable of `remember`
  change. A base URL that does not resolve (`BASE_URL_UNRESOLVED`) is given again.
- The key is never logged, stored by Hubloo, nor put on a command line. The address is an argument of
  `remember`, as its command line asks, which any process of the machine may read: an address with a
  user info or a query, which may carry a secret, or one that does not parse, is kept back, logged
  with the code `BASE_URL_WITH_USER_INFO`, `BASE_URL_WITH_QUERY` or `BASE_URL_INVALID`, once until the
  credentials change; the server keeps what it was given before.
