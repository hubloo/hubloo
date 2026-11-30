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
  `itemtest`, `eventtest`, `storetest`, `projecttest`, `commandtest`, `connectortest`,
  `historytest`, `importertest`, `workspacetest`, `searchtest`, `identitytest` and `executortest`
  (under `internal/<domain>/`), and the database of the SQLite tests,
  `internal/database/sqlite/sqlitetest`. A new suite is added to both lists; any other test helper
  counts.
- `internal/e2e` runs the whole service end to end, as `make test-go` does with every package: the
  real modules, a SQLite database in a temporary data directory and the real Unix socket, with the
  test binary standing in for `hubloo-runner` and `claude`, as the tests of `internal/runner` do. It
  drives a session through the API and the stream as the app does, and restarts the service on the
  same data. It never calls a model nor the network, and stays within a few seconds under the race
  detector.
- Swift: Swift Testing, in the packages of `swift/` (`DesignSystem`, `Kit`, `Features`) and of
  `apps/mac/` (`ServiceSetup`, `Notifications`), every one listed in `SWIFT_PACKAGES`
  (`make test-swift`). What touches macOS sits behind a protocol the tests replace with a fake:
  `ServiceInstaller` for launchd, `NotificationCenterClient` for the notification center.
- Before pushing: `make lint` and `make test`.
