# Configuration

- The service needs no environment: every setting has a default (`internal/config`).
- The environment is read only by `pkg/kit/config`, into structs tagged `env:"…"`.
- The settings of a user (model, mode, overrides, keys) live in the app, synced by iCloud, and are
  never synced to a service: the app sends a full snapshot when it creates a session, and the
  service keeps it with the session.

| Variable                     | Default                                                                                                           |
| ---------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `HUBLOO_DATA_DIR`            | `~/Library/Application Support/Hubloo` (macOS), `~/.local/share/hubloo`                                           |
| `HUBLOO_RUNNER_PATH`         | `hubloo-runner` next to the `hubloo` executable, then in `PATH`                                                   |
| `HUBLOO_GITHUB_CLIENT_ID`    | none: the public client id of the OAuth App the app logs in to                                                    |
| `HUBLOO_CLAUDE_PROJECTS_DIR` | `$CLAUDE_CONFIG_DIR/projects`, else `~/.claude/projects`: the history the claudecode executor imports and resumes |
| `CLAUDE_CONFIG_DIR`          | none: the configuration folder of Claude Code, as Claude Code reads it                                            |
| `LOG_LEVEL`                  | `info`                                                                                                            |
| `LOG_PRETTY`                 | `false`                                                                                                           |
| `HUBLOO_DEBUG_RUNNER`        | `false`; developers only: keeps the stderr of the runners in a file                                               |
| `HUBLOO_PPROF`               | `false`; developers only: serves the profiles of the service on `pprof.sock` in the data directory                |

The Mac app reads no environment: `HUBLOO_GITHUB_CLIENT_ID` is a build setting of it, set at build
time and kept in its Info.plist (docs/connectors.md).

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
