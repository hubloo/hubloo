# Testing

- Every change comes with its tests. Go and the runner keep 90 % of statements covered
  (`make test-go`, `make test-runner`); the entry points and generated code are left out.
- Go: testify, the race detector, `t.Context()`, temporary directories (`t.TempDir()`, or
  `os.MkdirTemp("/tmp", …)` when a Unix socket needs a short path).
- Each interface has a contract suite that every implementation runs.
- Swift: Swift Testing, in the packages of `swift/` (`make test-swift`).
- Before pushing: `make lint` and `make test`.
