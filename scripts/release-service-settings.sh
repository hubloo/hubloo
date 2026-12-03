#!/usr/bin/env bash
# Prints the settings of hubloo update that the release compiles into the service, as arguments of
# make: the feed of the archives of the service, next to the feed of the app, the public EdDSA key
# that signs both, and the team whose Developer ID signs the binaries (docs/release.md). Each comes
# from the environment, else from the Release build settings, which Xcode reads from
# apps/mac/Local.xcconfig; one that is set nowhere is left out, and a build without the feed or the
# key never updates itself.
#
#   GOOS=darwin GOARCH=arm64 make build $(scripts/release-service-settings.sh)
#
# SERVICE_FEED_URL, given, wins over the one next to SPARKLE_FEED_URL.
set -euo pipefail

fail() {
  echo "error: $*" >&2
  exit 1
}

root="$(cd "$(dirname "$0")/.." && pwd)"
settings=""
for name in SPARKLE_FEED_URL SPARKLE_PUBLIC_ED_KEY DEVELOPMENT_TEAM; do
  if [[ -n "${!name:-}" ]]; then
    continue
  fi
  if [[ -z "$settings" ]]; then
    settings="$(env -u MAKEFLAGS -u MFLAGS xcodebuild -project "$root/apps/mac/Hubloo.xcodeproj" -scheme Hubloo \
      -configuration Release -showBuildSettings 2>/dev/null)" || fail "xcodebuild cannot read the build settings"
  fi
  printf -v "$name" '%s' "$(sed -n "s/^ *$name = //p" <<<"$settings" | head -n 1)"
done

feed="${SERVICE_FEED_URL:-}"
if [[ -z "$feed" && -n "$SPARKLE_FEED_URL" ]]; then
  feed="${SPARKLE_FEED_URL%/*}/service-appcast.xml"
fi

# The values reach the command line of the linker: nothing but what each may hold.
arguments=()
if [[ -n "$feed" ]]; then
  [[ "$feed" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~-]+)*$ ]] || fail "the feed of the service is not an https URL: $feed"
  arguments+=("SERVICE_FEED_URL=$feed")
fi
if [[ -n "$SPARKLE_PUBLIC_ED_KEY" ]]; then
  [[ "$SPARKLE_PUBLIC_ED_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] ||
    fail "SPARKLE_PUBLIC_ED_KEY is not the base64 of an EdDSA public key"
  arguments+=("SPARKLE_PUBLIC_ED_KEY=$SPARKLE_PUBLIC_ED_KEY")
fi
if [[ -n "$DEVELOPMENT_TEAM" ]]; then
  [[ "$DEVELOPMENT_TEAM" =~ ^[A-Z0-9]{10}$ ]] || fail "DEVELOPMENT_TEAM is not a team identifier: $DEVELOPMENT_TEAM"
  arguments+=("DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
fi
echo "${arguments[*]-}"
