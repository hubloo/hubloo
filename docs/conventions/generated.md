# Generated code

- Never edit generated code by hand: mocks (`make generate`), and later the code generated from
  `proto/`.
- Generated code is committed, in its own commit, and CI fails when it drifts (`make drift`).
