#!/usr/bin/env bash
# Installs the Swift tools a CI job needs, from their release archives into ~/.local/bin: seconds,
# where Homebrew takes minutes to update itself first. The versions are pinned here.
#
#   scripts/ci-swift-tools.sh swiftlint|xcodegen …
set -euo pipefail

SWIFTLINT_VERSION=0.65.1
XCODEGEN_VERSION=2.49.0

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
    *)
      echo "unknown tool: $tool" >&2
      exit 2
      ;;
  esac
done
