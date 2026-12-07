# Configuration

- The service needs no environment: every setting has a default (`internal/config`).
- The environment is read only by `pkg/kit/config`, into structs tagged `env:"…"`, and whole by its
  `Environ`, which the environment of the agents starts from.
- The settings of a user (model, mode, overrides, keys, folders) live in the app, synced by iCloud, and are
  never synced to a service: the app sends a full snapshot when it creates a session, and the
  service keeps it with the session.

| Variable                     | Default                                                                                                           |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `HUBLOO_DATA_DIR`            | `~/Library/Application Support/Hubloo` (macOS), `~/.local/share/hubloo`                                           |
| `HUBLOO_RUNNER_PATH`         | `hubloo-runner` next to the `hubloo` executable, then in `PATH`                                                   |
| `HUBLOO_GITHUB_CLIENT_ID`    | none: the public client id of the OAuth App the app logs in to                                                    |
| `HUBLOO_CLAUDE_PROJECTS_DIR` | `$CLAUDE_CONFIG_DIR/projects`, else `~/.claude/projects`: the history the claudecode executor imports and resumes |
| `CLAUDE_CONFIG_DIR`          | none: the configuration folder of Claude Code, as Claude Code reads it                                            |
| `HUBLOO_NETWORK`             | `off`; `mtls` or `cloudflare` opens the network listener (docs/remote.md)                                         |
| `HUBLOO_NETWORK_ADDRESS`     | `:7443`: the address of the network listener; in `cloudflare`, its port on `127.0.0.1`                            |
| `HUBLOO_PUBLIC_URL`          | none: the `https` address the apps reach the network listener at, written in the pairing codes                    |
| `LOG_LEVEL`                  | `info`                                                                                                            |
| `LOG_PRETTY`                 | `false`                                                                                                           |
| `HUBLOO_DEBUG_RUNNER`        | `false`; developers only: keeps the stderr of the runners in a file                                               |
| `HUBLOO_PPROF`               | `false`; developers only: serves the profiles of the service on `pprof.sock` in the data directory                |
| `HUBLOO_NO_CONNECTORS`       | `false`; developers only: keeps the connectors from GitHub and every outside service                              |

The Mac app reads no environment: `HUBLOO_GITHUB_CLIENT_ID` is a build setting of it, set at build
time and kept in its Info.plist (docs/connectors.md).

Nor does it take an argument, but for the visual checks of the developers (testing.md):
`--scratch-service <socket>` runs it as a scratch instance, which follows the service listening on
that socket and leaves the Mac alone (no launchd job, no login item, no update check, no
notification, no menu bar item, its cache, settings and secrets in memory), and
`--scratch-display <id>` shows its window on that display and lets the harness drive it. Only a
copy whose bundle identifier starts with `com.hubloo.app.scratch.`, as `scripts/visual-harness.sh`
makes one, heeds them: the app of the user ignores them, whoever passes them.

## The environment of the agents

launchd starts the service with a handful of variables and a `PATH` of the system folders alone
(`/usr/bin:/bin:/usr/sbin:/sbin`), where the tools of the user are missing. The agents run with the
environment of the login shell of the user instead, as a terminal gives it (`internal/userenv`):

- The service reads the login shell from the user record (`id -P` on macOS, `getent passwd`
  elsewhere), never from `SHELL`. At its start, it runs it as an interactive login shell (`-l -i
  -c`), in the home directory, with no stdin and in a session of its own, and has it print its
  environment with `env -0` between two markers: what the startup files print around them is
  ignored. csh and tcsh take `-l` only alone: they are given it, and the command on stdin, so that
  they read their `.cshrc` and their `.login`.
- While the shell runs, `HUBLOO_RESOLVING_ENVIRONMENT=1`. A startup file tests it to skip what an
  agent does not need, and above all what starts a process in the background (`… &`, an
  `ssh-agent`, a daemon): the service kills such a process only with a shell that times out, or
  when it stops, so every resolution would leave one more behind. In sh, bash or zsh:
  `[ -n "$HUBLOO_RESOLVING_ENVIRONMENT" ] || eval "$(ssh-agent -s)"`.
- The shell has 5 s. Past them, or when it prints no environment, it is killed with what it
  started, the service logs a warning, and the agents run with the environment of the service,
  `~/.local/bin`, `/opt/homebrew/bin`, `/opt/homebrew/sbin`, `/usr/local/bin` and `~/go/bin` first in
  its `PATH`, those that exist.
- The environment of the agents is the one of the service overlaid with the one of the shell, but
  for the variables of launchd (`XPC_SERVICE_NAME`, `XPC_FLAGS`, `OSLogRateLimit`,
  `LaunchInstanceID`, `__CFBundleIdentifier`), dropped from both, those of the run of the shell
  (`PWD`, `OLDPWD`, `SHLVL`, `_`), and those the service decides, over which the shell has no say:
  `HUBLOO_*`, and the `CLAUDE_*` and `ANTHROPIC_*` of Claude Code, which the settings of a session
  give and the service reads for the provider, the account and the model of an agent. The variables
  of the session apply over it all.
- An environment serves 5 minutes; the next agent to start after resolves it again, so that a tool
  installed meanwhile is found without a restart. That agent waits a second at most, then starts
  with the last environment, as it does when the shell fails.
- What must not wait for the shell at all, as the start of a session asking `remember` whether to
  plug it (remember.md), takes the environment known then (`Environment.EnvironNow`): the last one,
  whatever its age, else the environment of the service with the folders of tools first.
- The service looks for `claude` in its own `PATH`, then in the one of the agents, then where the
  installers of Claude Code put it: a `claude` installed through nvm or mise is found.
- The logs hold the shell, how many variables it gave and how long it took, never a value: one may
  be a token.

## Switches for developers

`HUBLOO_DEBUG_RUNNER` is a switch for debugging hubloo itself. The stderr of a runner can hold a
prompt, so the service logs only how many lines and bytes it wrote, never its text, switch on or
off. With the switch on, the text goes to `runner-stderr.log` in the data directory, a file readable
by its owner alone (`0600`), kept apart from the logs and moved aside to `runner-stderr.log.1` once
past 1 MiB. It is the one place a prompt may be stored in clear: never turn it on for a user.

`HUBLOO_PPROF` is a switch for profiling hubloo itself. On, the service serves `net/http/pprof`
under `/debug/pprof/` on `pprof.sock`, a Unix socket of the data directory only its owner opens,
never on a network port; off, it opens nothing. `curl --unix-socket <data dir>/pprof.sock
http://h/debug/pprof/heap -o heap.pb.gz` then `go tool pprof heap.pb.gz` reads a profile. A profile
holds no text of the user, but a goroutine dump names what runs: never turn it on for a user.
