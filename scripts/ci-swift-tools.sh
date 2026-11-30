#!/usr/bin/env bash
# Installs the Swift tools a CI job needs, from their release archives into ~/.local/bin: seconds,
# where Homebrew takes minutes to update itself first. The versions are pinned here, except the
# one of protoc-gen-swift, which is the SwiftProtobuf the Makefile pins.
#
#   scripts/ci-swift-tools.sh swiftlint|xcodegen|protoc-gen-swift …
#
# Run it from the root of the repository. Locally, `scripts/ci-swift-tools.sh protoc-gen-swift`
# installs the plugin `make generate-swift` runs.
set -euo pipefail

SWIFTLINT_VERSION=0.65.1
XCODEGEN_VERSION=2.49.0
SWIFT_PROTOBUF_VERSION="$(sed -n 's/^SWIFT_PROTOBUF_VERSION := //p' Makefile)"

bin="$HOME/.local/bin"
mkdir -p "$bin"
echo "$bin" >>"${GITHUB_PATH:-/dev/null}"
work="$(mktemp -d)"

for tool in "$@"; do
  case "$tool" in
    swiftlint)
      curl -fsSL -o "$work/swiftlint.zip" \
        "https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/portable_swiftlint.zip"
      unzip -oq "$work/swiftlint.zip" swiftlint -d "$bin"
      ;;
    xcodegen)
      curl -fsSL -o "$work/xcodegen.zip" \
        "https://github.com/yonaskolb/XcodeGen/releases/download/${XCODEGEN_VERSION}/xcodegen.zip"
      # XcodeGen finds its setting presets next to the path it was started from: its own bin/ goes
      # on the PATH, never a link to it.
      unzip -oq "$work/xcodegen.zip" -d "$HOME/.local/opt"
      echo "$HOME/.local/opt/xcodegen/bin" >>"${GITHUB_PATH:-/dev/null}"
      ;;
    protoc-gen-swift)
      # SwiftProtobuf publishes no binary of its plugin: it is built from the sources of the tag,
      # into ~/.local/opt/protoc-gen-swift, the folder CI caches by version. A debug build takes
      # half the time of a release one and generates the same code.
      curl -fsSL -o "$work/swift-protobuf.tar.gz" \
        "https://github.com/apple/swift-protobuf/archive/refs/tags/${SWIFT_PROTOBUF_VERSION}.tar.gz"
      tar -xzf "$work/swift-protobuf.tar.gz" -C "$work"
      swift build --package-path "$work/swift-protobuf-${SWIFT_PROTOBUF_VERSION}" -c debug \
        --product protoc-gen-swift
      mkdir -p "$HOME/.local/opt/protoc-gen-swift"
      cp "$work/swift-protobuf-${SWIFT_PROTOBUF_VERSION}/.build/debug/protoc-gen-swift" \
        "$HOME/.local/opt/protoc-gen-swift/"
      ;;
    *)
      echo "unknown tool: $tool" >&2
      exit 2
      ;;
  esac
done
