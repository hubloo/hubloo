# TypeScript style

The runner (`apps/runner`) follows the tooling of octopod:

- TypeScript in its strictest settings (`tsconfig.json`), relative imports with the `.js`
  extension.
- Oxlint, type-aware, from the shared `oxlint.base.mts`; oxfmt formats; knip finds unused code.
- vitest with `describe.concurrent` when the tests of a suite share nothing, each test using the
  `expect` of its context; 90 % of statements covered.
- Built with `bun build --compile` into a standalone executable (`make runner`); never run with
  Node in production.
- Dependencies are installed with pnpm (`make install`, `pnpm-lock.yaml` at the root of the
  workspace), never with `bun install`: Bun only compiles. `.gitignore` drops the `bun.lock` a stray
  `bun install` writes.
