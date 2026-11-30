# Configuration

- The service needs no environment: every setting has a default (`internal/config`).
- The environment is read only by `pkg/kit/config`, into structs tagged `env:"…"`.
- The settings of a user (model, mode, overrides, keys) live in the app, synced by iCloud, and are
  never synced to a service: the app sends a full snapshot when it creates a session, and the
  service keeps it with the session.

| Variable                  | Default                                                                 |
| ------------------------- | ----------------------------------------------------------------------- |
| `HUBLOO_DATA_DIR`         | `~/Library/Application Support/Hubloo` (macOS), `~/.local/share/hubloo` |
| `LOG_LEVEL`               | `info`                                                                  |
| `LOG_PRETTY`              | `false`                                                                 |
| `HUBLOO_GITHUB_CLIENT_ID` | none: the public client id of the GitHub App the app logs in to         |
| Variable                  | Default                                                                 |
| --------------------      | ----------------------------------------------------------------------- |
| `HUBLOO_DATA_DIR`         | `~/Library/Application Support/Hubloo` (macOS), `~/.local/share/hubloo` |
| `HUBLOO_RUNNER_PATH`      | `hubloo-runner` next to the `hubloo` executable, then in `PATH`         |
| `LOG_LEVEL`               | `info`                                                                  |
| `LOG_PRETTY`              | `false`                                                                 |
