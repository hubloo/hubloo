# hubloo

Hubloo drives coding agents from a native app. Each machine runs the hubloo service (`apps/hubloo`,
Go, Fx), which keeps its state in its own database and runs each agent session in a runner process
(`apps/runner`, TypeScript compiled by Bun, on the Claude Agent SDK). The app (`apps/mac`, SwiftUI,
macOS 26) only displays and commands, over a Unix socket today.

## Hard rule

**Before you touch a topic, read the doc that covers it.** Do not infer rules from the existing
code. If a doc and the code disagree, the doc wins: fix the code, or update the doc in the same
change.

| Topic                                           | Doc                                                                    |
| ----------------------------------------------- | ---------------------------------------------------------------------- |
| Architecture, the rule of abstraction           | [docs/conventions/architecture.md](docs/conventions/architecture.md)   |
| Go code: layout, Fx, interfaces, naming, errors | [docs/conventions/go-style.md](docs/conventions/go-style.md)           |
| TypeScript: the runner                          | [docs/conventions/ts-style.md](docs/conventions/ts-style.md)           |
| Swift: the app, the packages, the design system | [docs/conventions/swift-style.md](docs/conventions/swift-style.md)     |
| Storage: repositories, SQL, migrations          | [docs/conventions/persistence.md](docs/conventions/persistence.md)     |
| Tests, coverage                                 | [docs/conventions/testing.md](docs/conventions/testing.md)             |
| Comments                                        | [docs/conventions/comments.md](docs/conventions/comments.md)           |
| Branches, commits, pull requests                | [docs/conventions/git.md](docs/conventions/git.md)                     |
| Configuration, environment variables            | [docs/conventions/config.md](docs/conventions/config.md)               |
| Generated code                                  | [docs/conventions/generated.md](docs/conventions/generated.md)         |
| API: evolving proto/, versions, view catalogue  | [docs/conventions/api-evolution.md](docs/conventions/api-evolution.md) |
| Releases: signing, notarization, updates        | [docs/release.md](docs/release.md)                                     |
| Connectors: GitHub, the poller, the rate limit  | [docs/connectors.md](docs/connectors.md)                               |
| Remote machines: network port, keys, pairing    | [docs/remote.md](docs/remote.md)                                       |
| Colony: worksites, environments of sessions     | [docs/colony.md](docs/colony.md)                                       |
| Tools of a machine: the doctor, the settings    | [docs/tools.md](docs/tools.md)                                         |
| Remember: the memory of agents, per user        | [docs/remember.md](docs/remember.md)                                   |
| Cards: what the agent shows, adding an element  | [docs/cards.md](docs/cards.md)                                         |
| Tasks: spaces, tasks, artefacts, their screens  | [docs/tasks.md](docs/tasks.md)                                         |

## Layout

```
apps/hubloo/        the service and its command line (bin/hubloo)
apps/runner/        the runner of one agent session (bin/hubloo-runner)
apps/mac/           the Mac app (XcodeGen project.yml, Sources/, AppIcon.icon, Assets.xcassets, ServiceSetup/, Notifications/)
internal/<domain>/  the packages of the service, one Fx module each
pkg/kit/            the shared kit: cli, config, logger
pkg/version/        the build metadata
swift/DesignSystem/ the tokens, themes and components of the apps
swift/Kit/          the client of the services: transport, protocol, sync, cache, store
swift/Features/     the screens of the apps, one target per feature, and the window that holds them
scripts/            repository scripts
```

## Everyday commands

`make help` lists them. The ones you need most: `make build`, `make lint`, `make test`,
`make generate`, `make drift`, `make mac`. `make mac` builds the app optimized, as the owner runs it;
`make mac-debug` builds it unoptimized, for the debugger.

`make generate-swift` runs the `protoc-gen-swift` of the version of SwiftProtobuf the Kit package
pins, which `scripts/ci-swift-tools.sh protoc-gen-swift` builds into `~/.local/opt`, as CI does.

## Language

Everything in the repository is written in English: code, comments, docs, error messages and logs.
The app shows English or French, following the languages of the Mac: its strings are written in
English in the code and translated in the String Catalog of their target (docs/conventions/swift-style.md).

## Never

- Mention Claude or any AI in commits, PR titles, PR descriptions or code comments.
- Commit anything under `docs/superpowers/` or `.superpowers/`.
- Read the environment outside `pkg/kit/config`.
- Log, store in clear or return a prompt, a response, a key or a token. The two exceptions are the
  developer file of `HUBLOO_DEBUG_RUNNER`, outside the logs (docs/conventions/config.md), and the
  files of the artefacts of the tasks (docs/tasks.md).
- Edit generated code by hand.
- Write a color, a font or a spacing outside `swift/DesignSystem`.
