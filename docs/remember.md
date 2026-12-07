# Remember

[Remember](https://github.com/hubloo/remember) is the server memory of coding agents: what the
agents of a person learn in one session, on one machine, the agents of that person find again in the
next, on any machine. Each person runs their own server of Remember, on a machine and at an address
they choose; each machine they work on runs `remember`, joined to that server. Hubloo uses it the
way it uses Colony (colony.md): installed once on a machine, then found by Hubloo, which shows its
state and joins each user to their server from the app.

Hubloo never installs, configures nor runs the server of Remember.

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

The service runs `remember` for the user a request acts for, and for nobody else: a request that
names no user runs it for nobody. Only `hubloo doctor`, run from a shell of the Mac, looks at the
remember of the user of that shell, the default user (`remember.NewForShell`).

A user removed keeps their home on the disk, as their conversations: Remember forgets the machine on
their server only when it is removed there.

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
and its problem, if any. The tool tells:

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

A Remember not used fails no check.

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
