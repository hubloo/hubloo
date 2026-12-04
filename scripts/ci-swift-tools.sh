#!/usr/bin/env bash
# Installs the Swift tools a CI job needs, from their release archives into ~/.local/bin: seconds,
# where Homebrew takes minutes to update itself first. The versions are pinned here, except the
# one of protoc-gen-swift, which is the SwiftProtobuf the Makefile pins. The archives of swiftlint
# and xcodegen are checked against the SHA-256 pinned next to their versions, the downloads retry
# on transient errors, and a tool already installed at its version is left alone, so CI can cache
# them.
#
#   scripts/ci-swift-tools.sh swiftlint|xcodegen|protoc-gen-swift …
#
# Run it from the root of the repository. Locally, `scripts/ci-swift-tools.sh protoc-gen-swift`
# installs the plugin `make generate-swift` runs.
set -euo pipefail

# The CI cache of swiftlint and xcodegen is keyed on these four lines: keep one assignment per line.
SWIFTLINT_VERSION=0.65.1
SWIFTLINT_SHA256=c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0
XCODEGEN_VERSION=2.49.0
XCODEGEN_SHA256=ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53
SWIFT_PROTOBUF_VERSION="$(sed -n 's/^SWIFT_PROTOBUF_VERSION := //p' Makefile)"

# The folders this script adds to the PATH, ~/.local/bin and the bin of xcodegen, are also on the
# fixed PATH of scripts/ci-env.sh: a folder added here goes there too.
bin="$HOME/.local/bin"
opt="$HOME/.local/opt"
mkdir -p "$bin" "$opt"
echo "$bin" >>"${GITHUB_PATH:-/dev/null}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# download <url> <file> [sha256]: retries transient errors (a 5xx from the host, a reset
# connection), bounds each attempt, and verifies the checksum when one is given.
download() {
  curl --fail --silent --show-error --location \
    --retry 5 --retry-all-errors --retry-delay 2 \
    --connect-timeout 10 --max-time 120 \
    -o "$2" "$1"
  if [[ -n "${3:-}" ]]; then
    echo "$3  $2" | shasum -a 256 -c --quiet - ||
      { echo "checksum mismatch for $1" >&2; exit 1; }
  fi
}

for tool in "$@"; do
  case "$tool" in
    swiftlint)
      if [[ "$("$bin/swiftlint" --version 2>/dev/null || true)" == "$SWIFTLINT_VERSION" ]]; then
        echo "swiftlint $SWIFTLINT_VERSION already installed"
        continue
      fi
      download "https://github.com/realm/SwiftLint/releases/download/${SWIFTLINT_VERSION}/portable_swiftlint.zip" \
        "$work/swiftlint.zip" "$SWIFTLINT_SHA256"
      unzip -oq "$work/swiftlint.zip" swiftlint -d "$bin"
      ;;
    xcodegen)
      # XcodeGen finds its setting presets next to the path it was started from: its own bin/ goes
      # on the PATH, never a link to it.
      echo "$opt/xcodegen/bin" >>"${GITHUB_PATH:-/dev/null}"
      if [[ "$("$opt/xcodegen/bin/xcodegen" --version 2>/dev/null || true)" == *"$XCODEGEN_VERSION" ]]; then
        echo "xcodegen $XCODEGEN_VERSION already installed"
        continue
      fi
      download "https://github.com/yonaskolb/XcodeGen/releases/download/${XCODEGEN_VERSION}/xcodegen.zip" \
        "$work/xcodegen.zip" "$XCODEGEN_SHA256"
      rm -rf "$opt/xcodegen"
      unzip -oq "$work/xcodegen.zip" -d "$opt"
      ;;
    protoc-gen-swift)
      # SwiftProtobuf publishes no binary of its plugin: it is built from the sources of the tag,
      # into ~/.local/opt/protoc-gen-swift, the folder CI caches by version. A debug build takes
      # half the time of a release one and generates the same code.
      download "https://github.com/apple/swift-protobuf/archive/refs/tags/${SWIFT_PROTOBUF_VERSION}.tar.gz" \
        "$work/swift-protobuf.tar.gz"
      tar -xzf "$work/swift-protobuf.tar.gz" -C "$work"
      swift build --package-path "$work/swift-protobuf-${SWIFT_PROTOBUF_VERSION}" -c debug \
        --product protoc-gen-swift
      mkdir -p "$opt/protoc-gen-swift"
      cp "$work/swift-protobuf-${SWIFT_PROTOBUF_VERSION}/.build/debug/protoc-gen-swift" \
        "$opt/protoc-gen-swift/"
      ;;
    *)
      echo "unknown tool: $tool" >&2
      exit 2
      ;;
  esac
done
