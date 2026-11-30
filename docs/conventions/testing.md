# Testing

- Every change comes with its tests. Go and the runner keep 90 % of statements covered
  (`make test-go`, `make test-runner`); the entry points and generated code are left out.
- Go: testify, the race detector, `t.Context()`, temporary directories (`t.TempDir()`, or
  `os.MkdirTemp("/tmp", …)` when a Unix socket needs a short path).
- Each interface has a contract suite that every implementation runs: a package
  `<interface>test` next to the interface (`internal/session/sessiontest`) whose `Run` takes a
  constructor. Its statements are left out of the coverage, the tests of the implementations run
  them.
- Swift: Swift Testing, in the packages of `swift/` (`make test-swift`).
- Before pushing: `make lint` and `make test`.
