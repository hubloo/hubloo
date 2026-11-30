# Hubloo

A native macOS app (iOS later) to drive coding agents, and the service that runs them on each
machine.

- `apps/hubloo` — the service and its command line, one binary (`hubloo serve`, `hubloo version`,
  `hubloo doctor`).
- `apps/runner` — the TypeScript runner that drives an agent session through the Claude Agent SDK,
  compiled with Bun and embedded in the service.
- `apps/mac` — the SwiftUI app.
- `swift/` — the Swift packages the apps share: the design system and the client kit.

Start with [AGENTS.md](AGENTS.md): it lists the conventions and the everyday commands.
