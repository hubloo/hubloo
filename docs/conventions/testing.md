# Testing

- Every change comes with its tests. Go and the runner keep 90 % of statements covered
  (`make test-go`, `make test-runner`); the entry points and generated code are left out.
- Go: testify, the race detector, `t.Context()`, temporary directories (`t.TempDir()`, or
  `os.MkdirTemp("/tmp", …)` when a Unix socket needs a short path).
- A test that measures speed is built without the race detector (`//go:build !race`), which slows
  SQLite down tens of times; `scripts/coverage.sh` runs it apart, by its name.
- Each interface has a contract suite that every implementation runs: a package
  `internal/<domain>/<domain>test` next to the interface (`internal/session/sessiontest`) whose
  `Run` takes a constructor.
- Left out of the coverage, since the tests of the implementations run them, and listed one by one
  in `scripts/coverage.sh`: the contract suites `keystoretest`, `usertest`, `sessiontest`,
  `itemtest`, `eventtest`, `storetest`, `connectortest`, `workspacetest` and `searchtest` (under
  `internal/<domain>/`), and the database of the SQLite tests, `internal/database/sqlite/sqlitetest`.
  A new suite is added to both lists; any other test helper counts.
- Swift: Swift Testing, in the packages of `swift/` and `apps/mac/` (`make test-swift`), with fakes
  for what touches macOS (`ServiceInstaller`).
  `itemtest`, `eventtest`, `storetest`, `connectortest`, `workspacetest`, `searchtest` and
  `identitytest` (under `internal/<domain>/`), and the database of the SQLite tests,
  `internal/database/sqlite/sqlitetest`. A new suite is added to both lists; any other test helper
  counts.
- Swift: Swift Testing, in the packages of `swift/` (`make test-swift`).
- Before pushing: `make lint` and `make test`.
