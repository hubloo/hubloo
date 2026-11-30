.DEFAULT_GOAL := help
SHELL := /bin/bash

SHA ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)
LDFLAGS := -s -w -X github.com/hubloo/hubloo/pkg/version.Version=$(SHA) -X github.com/hubloo/hubloo/pkg/version.Commit=$(SHA)
RUNNER := apps/runner
SWIFT_PACKAGES := swift/DesignSystem swift/Kit
SWIFT_SOURCES := apps/mac/Sources $(addsuffix /Sources,$(SWIFT_PACKAGES)) $(addsuffix /Tests,$(SWIFT_PACKAGES)) $(addsuffix /Package.swift,$(SWIFT_PACKAGES))
MAC_DERIVED := .build/mac

.PHONY: help
help: ## List targets
	@grep -hE '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

.PHONY: install
install: ## Install the JS dependencies and the git hooks
	pnpm install

.PHONY: generate
generate: ## Regenerate the mocks (mockery)
	go tool mockery

.PHONY: build
build: runner hubloo ## Build the runner and the service into bin/

.PHONY: runner
runner: ## Compile the runner into a standalone executable (bin/hubloo-runner)
	cd $(RUNNER) && bun build src/main.ts --compile --minify --define 'process.env.HUBLOO_RUNNER_VERSION="$(SHA)"' --outfile ../../bin/hubloo-runner

.PHONY: hubloo
hubloo: ## Build the service and its command line (bin/hubloo)
	CGO_ENABLED=0 go build -trimpath -ldflags "$(LDFLAGS)" -o bin/hubloo ./apps/hubloo

.PHONY: lint
lint: lint-go lint-runner lint-swift ## Lint everything and check the formatting
	pnpm exec oxfmt --check

.PHONY: lint-go
lint-go: ## Lint and check the formatting of Go
	go tool golangci-lint run ./...
	go tool golangci-lint fmt --diff ./...

.PHONY: lint-runner
lint-runner: ## Lint, typecheck and look for unused code in the runner
	pnpm --dir $(RUNNER) lint
	pnpm --dir $(RUNNER) typecheck
	pnpm --dir $(RUNNER) knip

.PHONY: lint-swift
lint-swift: ## Check the formatting and lint the Swift sources
	swift format lint --recursive --strict $(SWIFT_SOURCES)
	swiftlint lint --strict --quiet

.PHONY: fmt
fmt: ## Format everything
	go tool golangci-lint fmt ./...
	pnpm exec oxfmt
	swift format --in-place --recursive $(SWIFT_SOURCES)

.PHONY: test
test: test-go test-runner test-swift ## Run every test

.PHONY: test-go
test-go: ## Run the Go tests with the race detector and the coverage threshold
	scripts/coverage.sh

.PHONY: test-runner
test-runner: ## Run the tests of the runner with their coverage threshold
	pnpm --dir $(RUNNER) test

.PHONY: test-swift
test-swift: ## Run the tests of the Swift packages
	@for package in $(SWIFT_PACKAGES); do (cd $$package && swift test) || exit 1; done

.PHONY: mac-project
mac-project: ## Generate the Xcode project of the Mac app (XcodeGen)
	cd apps/mac && xcodegen generate

.PHONY: mac
mac: mac-project ## Build the Mac app
	xcodebuild -project apps/mac/Hubloo.xcodeproj -scheme Hubloo -configuration Debug -derivedDataPath $(MAC_DERIVED) build

.PHONY: drift
drift: generate ## Fail when the generated files differ from what is committed
	@if [ -n "$$(git status --porcelain -- '**/mocks/**')" ]; then git status --short -- '**/mocks/**'; echo "generated files drifted: run make generate and commit" >&2; exit 1; fi
