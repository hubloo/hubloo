#!/usr/bin/env bash
# Installs the tools of the release workflow, from their release archives into ~/.local/bin, after
# checking them against the digests pinned here with their versions: they run where the signing
# secrets are, and sign_update holds the key the updates are signed with.
#
#   scripts/release-tools.sh git-cliff|sparkle|xcodegen|developer-id-ca …
#
# sparkle installs sign_update, and generate_keys, which creates the keys of the updates once.
# developer-id-ca puts the intermediate certificate of the Developer ID chain in
# ~/.local/share/hubloo/DeveloperIDG2CA.cer, for the keychain of the release.
set -euo pipefail

GIT_CLIFF_VERSION=2.14.2
GIT_CLIFF_SHA256=a0be97e237d440d34c5e508ec21d070b2c85cbb8be48a46a56f9a4e8bd247f05
SPARKLE_VERSION=2.10.1
SPARKLE_SHA256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
XCODEGEN_VERSION=2.49.0
XCODEGEN_SHA256=ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53
DEVELOPER_ID_CA_SHA256=f16cd3c54c7f83cea4bf1a3e6a0819c8aaa8e4a1528fd144715f350643d2df3a

bin="$HOME/.local/bin"
mkdir -p "$bin"
echo "$bin" >>"${GITHUB_PATH:-/dev/null}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# fetch url digest file: downloads url into file, and fails unless its digest matches.
fetch() {
  curl -fsSL -o "$3" "$1"
  echo "$2  $3" | shasum -a 256 -c --quiet
}

for tool in "$@"; do
  case "$tool" in
    git-cliff)
      fetch "https://github.com/orhun/git-cliff/releases/download/v${GIT_CLIFF_VERSION}/git-cliff-${GIT_CLIFF_VERSION}-aarch64-apple-darwin.tar.gz" \
        "$GIT_CLIFF_SHA256" "$work/git-cliff.tar.gz"
      tar -xzf "$work/git-cliff.tar.gz" -C "$work"
      install "$work/git-cliff-${GIT_CLIFF_VERSION}/git-cliff" "$bin/git-cliff"
      ;;
    sparkle)
      fetch "https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz" \
        "$SPARKLE_SHA256" "$work/sparkle.tar.xz"
      tar -xJf "$work/sparkle.tar.xz" -C "$work" ./bin/sign_update ./bin/generate_keys
      install "$work/bin/sign_update" "$work/bin/generate_keys" "$bin/"
      ;;
    xcodegen)
      fetch "https://github.com/yonaskolb/XcodeGen/releases/download/${XCODEGEN_VERSION}/xcodegen.zip" \
        "$XCODEGEN_SHA256" "$work/xcodegen.zip"
      # XcodeGen finds its setting presets next to the path it was started from: its own bin/ goes
      # on the PATH, never a link to it.
      unzip -oq "$work/xcodegen.zip" -d "$HOME/.local/opt"
      echo "$HOME/.local/opt/xcodegen/bin" >>"${GITHUB_PATH:-/dev/null}"
      ;;
    developer-id-ca)
      mkdir -p "$HOME/.local/share/hubloo"
      fetch https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer "$DEVELOPER_ID_CA_SHA256" \
        "$work/DeveloperIDG2CA.cer"
      install -m 644 "$work/DeveloperIDG2CA.cer" "$HOME/.local/share/hubloo/DeveloperIDG2CA.cer"
      ;;
    *)
      echo "unknown tool: $tool" >&2
      exit 2
      ;;
  esac
done
