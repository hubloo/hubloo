# Go style

## Layout

```
apps/hubloo/main.go   the one binary: declares the program and its commands, no logic
internal/app/         assembles the modules of the service
internal/config/      the env-tagged configuration of the service
internal/<domain>/    module.go, the code of the domain, mocks/
pkg/kit/              the shared kit: cli, config, logger
pkg/version/          the build metadata, set by -ldflags
```

Never add a `cmd/` directory.

## Fx

- One `var Module = fx.Module("<name>", ...)` per package.
- Constructors are named `New<Thing>` and return the interface.
- The package that owns a resource registers its lifecycle hooks.

## Interfaces and implementations

- The interface is exported and named after its role (`SessionRepository`, `Transport`); its
  implementations are unexported and named after their technology.
- Receivers use a full name (`s *socket`).
- `ctx context.Context` is the first parameter of anything that does I/O or can block.

## HTTP

The API is served by `net/http` on the configured transport. Routes are versioned in their path
(`/v1/…`).

## Errors

- Domain errors are sentinel values whose text is a stable `SCREAMING_SNAKE_CASE` code.
- Check with `errors.Is` / `errors.As`; wrap with `fmt.Errorf("context: %w", err)`.

## Logging

- `zerolog.Logger` is injected through Fx; the global logger is forbidden.
- Log fields, not formatted strings. Never log a prompt, a response, a key or a token.

## Enforced by the linter

`golangci-lint` forbids reading the environment outside `pkg/kit/config`, `fmt.Print*`, the global
logger, and imports of `internal/` or `apps/` from `pkg/`.
