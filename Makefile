.DEFAULT_GOAL := help
SHELL := /bin/bash

SHA ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)
# The version of the binaries: X.Y.Z for a release (make release-app VERSION=1.2.0), the short
# commit otherwise.
VERSION ?= $(SHA)
LDFLAGS = -s -w -X github.com/hubloo/hubloo/pkg/version.Version=$(VERSION) -X github.com/hubloo/hubloo/pkg/version.Commit=$(SHA) \
	$(UPDATE_LDFLAGS)
# The settings of hubloo update compiled into the service: the feed of the archives of the service,
# the public EdDSA key that signs it (SPARKLE_PUBLIC_ED_KEY, below), and the team whose Developer ID
# signs their binaries. make release-app reads them from apps/mac/Local.xcconfig
# (scripts/release-service-settings.sh); a build without the feed or the key never updates itself.
SERVICE_FEED_URL ?=
DEVELOPMENT_TEAM ?=
UPDATE := github.com/hubloo/hubloo/internal/update
UPDATE_LDFLAGS = $(if $(SERVICE_FEED_URL),-X $(UPDATE).FeedURL=$(SERVICE_FEED_URL)) \
	$(if $(SPARKLE_PUBLIC_ED_KEY),-X $(UPDATE).PublicKey=$(SPARKLE_PUBLIC_ED_KEY)) \
	$(if $(DEVELOPMENT_TEAM),-X $(UPDATE).TeamID=$(DEVELOPMENT_TEAM))
RUNNER := apps/runner
# The version of Claude Code the SDK of the runner was built and tested with.
CLAUDE_CODE_VERSION = $(shell node -p "require('./$(RUNNER)/node_modules/@anthropic-ai/claude-agent-sdk/package.json').claudeCodeVersion" 2>/dev/null || echo unknown)
SWIFT_PACKAGES := swift/DesignSystem swift/Kit swift/Features apps/mac/ServiceSetup apps/mac/Notifications
# The packages whose tests read the French of their string catalogs: Swift Build compiles the
# catalogs, the native build of SwiftPM does not (scripts/swift-test.sh).
SWIFT_BUILD_PACKAGES := swift/DesignSystem
# The Swift sources written by hand: never the code generated from proto/ (gen/).
SWIFT_SOURCES = $(shell find apps/mac/Sources $(SWIFT_PACKAGES) -name '*.swift' -not -path '*/gen/*' -not -path '*/.build/*')
MAC_DERIVED := .build/mac
# More flags for xcodebuild: CI skips fetching the packages its restored derived data already holds.
XCODEBUILD_FLAGS ?=
# More flags for swift test: CI builds no index, which only an editor reads.
SWIFT_TEST_FLAGS ?=
MAC_RESOLVED := apps/mac/Hubloo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
RELEASE_DERIVED := .build/release
# The version the app shows and Sparkle compares: the release, 0.0.0 for a development build.
APP_VERSION = $(if $(shell [[ "$(VERSION)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$$ ]] && echo release),$(VERSION),0.0.0)
# The identity the release is signed with; unset, the one Xcode signed it with, from the signing
# settings of apps/mac/Local.xcconfig, ad hoc without them.
SIGN_IDENTITY ?=
# The public EdDSA key of the Sparkle updates and their feed. Set, each wins over the one of
# apps/mac/Local.xcconfig; a build without a key and a feed never checks for updates. On the command
# line of xcodebuild, unlike in an xcconfig, // starts no comment.
SPARKLE_PUBLIC_ED_KEY ?=
SPARKLE_FEED_URL ?=
MAC_SPARKLE_FLAGS = $(if $(SPARKLE_PUBLIC_ED_KEY),SPARKLE_PUBLIC_ED_KEY='$(SPARKLE_PUBLIC_ED_KEY)') \
	$(if $(SPARKLE_FEED_URL),SPARKLE_FEED_URL='$(SPARKLE_FEED_URL)')
# The keychain profile of notarytool the release is notarized with. Unset, the
# HUBLOO_NOTARY_PROFILE of the Release build settings, as Xcode reads apps/mac/Local.xcconfig, and
# nothing is notarized when that is empty; -, nothing is notarized whatever it says.
NOTARY_PROFILE ?=
# The public client id of the OAuth App the app logs in to. Set, it wins over the one of
# apps/mac/Local.xcconfig; unset, xcodebuild reads that file.
HUBLOO_GITHUB_CLIENT_ID ?=
MAC_GITHUB_FLAGS = $(if $(HUBLOO_GITHUB_CLIENT_ID),HUBLOO_GITHUB_CLIENT_ID='$(HUBLOO_GITHUB_CLIENT_ID)')
# The tools CI installs prebuilt replace the `go tool` builds of go.mod there.
BUF ?= go tool buf
GOLANGCI_LINT ?= go tool golangci-lint
# The version of SwiftProtobuf the Kit package pins, which the protoc-gen-swift that generates its
# code must match.
SWIFT_PROTOBUF_VERSION := 1.41.0
# Where scripts/ci-swift-tools.sh installs that protoc-gen-swift; it goes first on the PATH.
PROTOC_GEN_SWIFT_DIR := $(HOME)/.local/opt/protoc-gen-swift

.PHONY: help
help: ## List targets
	@grep -hE '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

.PHONY: install
install: ## Install the JS dependencies and the git hooks
	pnpm install

.PHONY: generate
generate: generate-proto generate-swift ## Regenerate the code of proto/ and the mocks

.PHONY: generate-proto
generate-proto: ## Lint proto/, then generate its Go, TypeScript and OpenAPI, and the mocks
	$(BUF) lint
	$(BUF) generate
	pnpm exec oxfmt docs/api >/dev/null
	go tool mockery

.PHONY: generate-swift
generate-swift: ## Generate the Swift code of proto/ (protoc-gen-swift: scripts/ci-swift-tools.sh)
	@version="$$(PATH="$(PROTOC_GEN_SWIFT_DIR):$$PATH" protoc-gen-swift --version 2>/dev/null)"; [ "$$version" = "protoc-gen-swift $(SWIFT_PROTOBUF_VERSION)" ] || { \
		echo "protoc-gen-swift $(SWIFT_PROTOBUF_VERSION) is needed, found: $${version:-none} (scripts/ci-swift-tools.sh protoc-gen-swift)" >&2; exit 1; }
	PATH="$(PROTOC_GEN_SWIFT_DIR):$$PATH" $(BUF) generate --template buf.gen.swift.yaml --path proto/hubloo/v1

.PHONY: build
build: runner hubloo ## Build the runner and the service into bin/

.PHONY: runner
runner: ## Compile the runner into a standalone executable (bin/hubloo-runner)
	@# The bytecode spares every start of the runner the parse of its bundle; the format is
	@# ESM, which the bytecode otherwise defaults away from, for the top-level await of main.ts.
	cd $(RUNNER) && bun build src/main.ts --compile --minify --bytecode --format=esm \
		--define 'process.env.HUBLOO_RUNNER_VERSION="$(VERSION)"' \
		--define 'process.env.HUBLOO_CLAUDE_CODE_VERSION="$(CLAUDE_CODE_VERSION)"' \
		--outfile ../../bin/hubloo-runner
	@# bun build leaves the temporary file of the executable in the folder it ran from.
	rm -f $(RUNNER)/.*.bun-build

.PHONY: hubloo
hubloo: ## Build the service and its command line (bin/hubloo)
	CGO_ENABLED=0 go build -trimpath -ldflags "$(LDFLAGS)" -o bin/hubloo ./apps/hubloo

.PHONY: lint
lint: lint-go lint-runner lint-swift ## Lint everything and check the formatting
	pnpm exec oxfmt --check

.PHONY: lint-go
lint-go: ## Lint and check the formatting of Go
	$(GOLANGCI_LINT) run ./...
	$(GOLANGCI_LINT) fmt --diff ./...

.PHONY: lint-runner
lint-runner: ## Lint, typecheck and look for unused code in the runner
	pnpm --dir $(RUNNER) lint
	pnpm --dir $(RUNNER) typecheck
	pnpm --dir $(RUNNER) knip

.PHONY: lint-swift
lint-swift: ## Check the formatting and lint the Swift sources
	swift format lint --strict $(SWIFT_SOURCES)
	swiftlint lint --strict --quiet
	scripts/check-strings.sh

.PHONY: fmt
fmt: ## Format everything
	$(GOLANGCI_LINT) fmt ./...
	pnpm exec oxfmt
	swift format --in-place $(SWIFT_SOURCES)

.PHONY: test
test: test-go test-runner test-swift test-swift-release test-scripts ## Run every test

.PHONY: test-go
test-go: ## Run the Go tests with the race detector and the coverage threshold
	scripts/coverage.sh

.PHONY: test-runner
test-runner: ## Run the tests of the runner with their coverage threshold
	pnpm --dir $(RUNNER) test

.PHONY: test-scripts
test-scripts: ## Run the tests of the publication of a release, of the jobs CI runs and of the checks of the string catalogs, against fakes of the tools they drive
	scripts/release-publish_test.sh
	scripts/ci-changes_test.sh
	scripts/check-strings_test.sh

.PHONY: test-swift
test-swift: ## Run the tests of the Swift packages, side by side
	@SWIFT_BUILD_PACKAGES="$(SWIFT_BUILD_PACKAGES)" scripts/swift-test.sh $(SWIFT_TEST_FLAGS) -- $(SWIFT_PACKAGES)

# The tests built in release too, as the app is: the optimizer changes how some concurrent code
# behaves. Run next to test-swift, each waits for the lock of the .build of its package.
.PHONY: test-swift-release
test-swift-release: test-kit-release test-chat-release ## Run the tests of Kit and the invariants of the conversation built in release

# The job kit (release) of CI runs the tests of Kit alone: a release build of Features would take
# it past its time.
.PHONY: test-kit-release
test-kit-release: ## Run the tests of Kit built in release
	cd swift/Kit && swift test -c release -Xswiftc -enable-testing $(SWIFT_TEST_FLAGS)

# What the reader of the conversation sees, in release, as conversations of every shape are opened
# and lived (docs/conventions/testing.md); test-swift runs them in debug.
.PHONY: test-chat-release
test-chat-release: ## Hold the conversation to its invariants in release: every row laid out, placed and drawn in its frame
	cd swift/Features && swift test -c release -Xswiftc -enable-testing $(SWIFT_TEST_FLAGS) --filter 'TranscriptInvariantTests|TranscriptUnfoldTests|TranscriptDetailTests|TranscriptToolsToggleTests'

# The performance tests of the chat, built in release (testable, for the tests of the package). A
# test filter narrows them: make perf-swift PERF_FILTER=testStreamIntoLongSession.
PERF_FILTER ?= ChatPerformanceTests
.PHONY: perf-swift
perf-swift: ## Measure the chat in release: every scenario prints its frames, the metrics their signposts
	cd swift/Features && swift test -c release -Xswiftc -enable-testing $(SWIFT_TEST_FLAGS) --filter '$(PERF_FILTER)'

.PHONY: perf-swift-budget
perf-swift-budget: ## Hold the chat, the lists of the sidebar and the window to their budgets in release
	cd swift/Features && swift test -c release -Xswiftc -enable-testing $(SWIFT_TEST_FLAGS) --filter 'ChatBudgetTests|GroupBudgetTests|ChatBottomTests|ChatScaleTests|ChatToolsScaleTests|PeerMessageScaleTests|TranscriptListTests|TranscriptInvariantTests|TranscriptUnfoldTests|TranscriptDetailTests|TranscriptToolsToggleTests|ComposerInputTests|ChatRowsParityTests|SidebarBudgetTests|WindowBudgetTests'

# The Swift packages, for CI to cache the build of each.
.PHONY: print-swift-packages
print-swift-packages:
	@echo $(SWIFT_PACKAGES)

.PHONY: mac-project
mac-project: ## Generate the Xcode project of the Mac app (XcodeGen)
	cd apps/mac && xcodegen generate
	@# The packages of the app are pinned in apps/mac/Package.resolved. Without it in the project,
	@# Xcode would write them into the Package.resolved of swift/Kit.
	mkdir -p $(MAC_RESOLVED)
	ln -sfh ../../../../Package.resolved $(MAC_RESOLVED)/Package.resolved

# The app of every day is optimized, its packages too: unoptimized, it decodes the sessions forty
# times slower. It keeps the Debug configuration and its development signing (docs/release.md).
# make mac-debug leaves the code as the debugger reads it.
MAC_OPTIMIZATION ?= SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s ENABLE_TESTABILITY=NO
.PHONY: mac
mac: mac-project $(if $(HUBLOO_PREBUILT_SERVICE),,mac-service) ## Build the Mac app, optimized, with the service it embeds
	xcodebuild -project apps/mac/Hubloo.xcodeproj -scheme Hubloo -configuration Debug -derivedDataPath $(MAC_DERIVED) $(MAC_OPTIMIZATION) $(XCODEBUILD_FLAGS) $(MAC_GITHUB_FLAGS) build
	codesign --verify --deep --strict $(MAC_DERIVED)/Build/Products/Debug/Hubloo.app

.PHONY: mac-debug
mac-debug: ## Build the Mac app unoptimized, for the debugger, with the service it embeds
	@$(MAKE) --no-print-directory mac MAC_OPTIMIZATION=

.PHONY: check-string-keys
check-string-keys: ## Check the typed keys of the last build of the app against the string catalogs
	scripts/check-string-keys.sh $(MAC_DERIVED)

# The binaries the app embeds. HUBLOO_PREBUILT_SERVICE=1 embeds bin/ as it is: CI puts stubs there.
.PHONY: mac-service
mac-service:
	@for tool in go bun node; do command -v $$tool >/dev/null || { echo "$$tool is missing: the app embeds the service and the runner built with it" >&2; exit 1; }; done
	@$(MAKE) --no-print-directory build

.PHONY: release-app
release-app: mac-project ## Build the release app into dist/, signed and notarized as apps/mac/Local.xcconfig says (ad hoc without it)
	@for tool in go bun node; do command -v $$tool >/dev/null || { echo "$$tool is missing: the app embeds the service and the runner built with it" >&2; exit 1; }; done
	@# The service the app embeds is the one of the archive of the service: it reads the feed of
	@# hubloo update.
	settings="$$(scripts/release-service-settings.sh)" && GOOS=darwin GOARCH=arm64 $(MAKE) --no-print-directory build $$settings
	@# The Swift packages ignore the ARCHS of the project: without it on the command line, a build
	@# for any Mac compiles them for x86_64 too.
	xcodebuild -project apps/mac/Hubloo.xcodeproj -scheme Hubloo -configuration Release \
		-derivedDataPath $(RELEASE_DERIVED) -destination 'generic/platform=macOS' \
		ARCHS=arm64 MARKETING_VERSION=$(APP_VERSION) CURRENT_PROJECT_VERSION=$(APP_VERSION) \
		$(MAC_SPARKLE_FLAGS) $(MAC_GITHUB_FLAGS) $(XCODEBUILD_FLAGS) build
	rm -rf dist/Hubloo.app
	mkdir -p dist
	ditto $(RELEASE_DERIVED)/Build/Products/Release/Hubloo.app dist/Hubloo.app
	scripts/release-sign.sh dist/Hubloo.app '$(SIGN_IDENTITY)'
	NOTARY_PROFILE='$(NOTARY_PROFILE)' scripts/release-notarize-local.sh dist/Hubloo.app

.PHONY: dmg
dmg: release-app ## Build the release app, then its disk image dist/Hubloo-<version>.dmg and the archive of its service
	scripts/release-dmg.sh dist/Hubloo.app dist/Hubloo-$(APP_VERSION).dmg '$(SIGN_IDENTITY)'
	NOTARY_PROFILE='$(NOTARY_PROFILE)' scripts/release-notarize-local.sh dist/Hubloo-$(APP_VERSION).dmg
	@$(MAKE) --no-print-directory release-service

# The archive of the service alone, for a Mac without a screen (docs/release.md): the binaries the
# release app embeds, signed and notarized as they are there.
.PHONY: release-service
release-service: ## Package the service of dist/Hubloo.app into dist/hubloo-service-<version>.zip, notarized as the app is
	scripts/release-service.sh dist/Hubloo.app dist/hubloo-service-$(APP_VERSION).zip
	NOTARY_PROFILE='$(NOTARY_PROFILE)' scripts/release-notarize-local.sh dist/hubloo-service-$(APP_VERSION).zip

# Publishes a release to your bucket of updates (docs/release.md, Internal distribution): builds and
# checks it, then uploads it. DRY_RUN=1 or true does everything but the uploads, and prints them;
# 0 or nothing publishes, and any other value stops. PUBLISH_FLAGS takes --no-build or --ad-hoc
# (scripts/release-publish.sh). The recipe never names the variable MAKE: make runs such a recipe
# even under make -n, which would publish.
DRY_RUN ?=
PUBLISH_FLAGS ?=
.PHONY: publish
publish: ## Build, check and upload a release to your bucket of updates (VERSION=X.Y.Z, DRY_RUN=1)
	$(if $(filter-out 0 1 true,$(DRY_RUN)),$(error DRY_RUN is 1, true, 0 or nothing, not '$(DRY_RUN)'))
	scripts/release-publish.sh $(if $(filter 1 true,$(DRY_RUN)),--dry-run) $(PUBLISH_FLAGS) '$(VERSION)'

GENERATED_PROTO := '**/mocks/**' internal/gen apps/runner/src/gen docs/api
GENERATED_SWIFT := swift/Kit/Sources/Kit/gen

.PHONY: drift
drift: drift-proto drift-swift ## Fail when the generated code differs from what is committed

.PHONY: drift-proto
drift-proto: generate-proto ## Fail when the generated Go, TypeScript, OpenAPI or mocks drift
	@$(call check-drift,$(GENERATED_PROTO))

.PHONY: drift-swift
drift-swift: generate-swift ## Fail when the generated Swift code drifts
	@$(call check-drift,$(GENERATED_SWIFT))

define check-drift
	if [ -n "$$(git status --porcelain -- $(1))" ]; then git status --short -- $(1); echo "generated files drifted: run make generate and commit" >&2; exit 1; fi
endef
