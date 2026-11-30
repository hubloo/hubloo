# Configuration

- The service needs no environment: every setting has a default (`internal/config`).
- The environment is read only by `pkg/kit/config`, into structs tagged `env:"…"`.
- The settings of a user (model, mode, overrides, keys) live in the app, synced by iCloud, and are
  never synced to a service: the app sends a full snapshot when it creates a session, and the
  service keeps it with the session.

| Variable                     | Default                                                                 |
| ---------------------------- | ----------------------------------------------------------------------- |
| `HUBLOO_DATA_DIR`            | `~/Library/Application Support/Hubloo` (macOS), `~/.local/share/hubloo` |
| `HUBLOO_RUNNER_PATH`         | `hubloo-runner` next to the `hubloo` executable, then in `PATH`         |
| `HUBLOO_GITHUB_CLIENT_ID`    | none: the public client id of the GitHub App the app logs in to         |
| `HUBLOO_CLAUDE_PROJECTS_DIR` | `~/.claude/projects`, the history the claudecode executor imports       |
| `LOG_LEVEL`                  | `info`                                                                  |
| `LOG_PRETTY`                 | `false`                                                                 |
| `HUBLOO_DEBUG_RUNNER`        | `false`; developers only: logs the stderr of the runners, prompts too   |

The Mac app reads no environment: `HUBLOO_GITHUB_CLIENT_ID` is a build setting of it, set at build
time and kept in its Info.plist (docs/connectors.md).

`HUBLOO_DEBUG_RUNNER` is a switch for debugging hubloo itself: the stderr of a runner can hold a
prompt, so by default the service logs only how many lines and bytes it wrote.
