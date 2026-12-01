#!/usr/bin/env bash
# Signs a release build of the app, from the innermost code out, with the hardened runtime: the
# service and the runner of Contents/Helpers, the helpers of Sparkle, Sparkle, then the app. Then
# checks the signature and that every executable is built for Apple Silicon.
#
#   scripts/release-sign.sh dist/Hubloo.app "Developer ID Application: … (TEAMID)"
#   scripts/release-sign.sh dist/Hubloo.app -        # ad hoc, for a dry run
#   scripts/release-sign.sh dist/Hubloo.app          # the identity Xcode signed the app with
#
# Xcode signed the build already, with the identity and the provisioning profile of
# apps/mac/Local.xcconfig; everything is signed again here so that each piece of code carries the
# same identity, a secure timestamp, and the entitlements it needs, as notarization requires. The
# app keeps the entitlements Xcode gave it, its keychain group among them, but get-task-allow.
set -euo pipefail

app="$1"
identity="${2:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
contents="$app/Contents"
sparkle="$contents/Frameworks/Sparkle.framework/Versions/B"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Without an identity, the one Xcode signed the app with.
if [[ -z "$identity" ]]; then
  identity="$("$root/scripts/release-identity.sh" "$app")"
fi

# The entitlements of the app as Xcode resolved them, the team prefix of its keychain group
# expanded; none for an ad hoc build.
entitlements=()
if codesign -d --entitlements "$work/entitlements.plist" --xml "$app" 2>/dev/null && [[ -s "$work/entitlements.plist" ]]; then
  /usr/libexec/PlistBuddy -c 'Delete :com.apple.security.get-task-allow' "$work/entitlements.plist" >/dev/null 2>&1 || true
  if [[ "$(plutil -convert json -o - "$work/entitlements.plist")" != "{}" ]]; then
    entitlements=(--entitlements "$work/entitlements.plist")
  fi
fi

options=(--force --sign "$identity" --options runtime)
if [[ "$identity" == - ]]; then
  options+=(--timestamp=none)
else
  options+=(--timestamp)
fi

sign() {
  codesign "${options[@]}" "$@"
}

sign --identifier com.hubloo.service "$contents/Helpers/hubloo"
# The runner is a Bun executable: without allow-jit, JavaScriptCore falls back to its interpreter
# under the hardened runtime, many times slower. It needs no other exception.
sign --identifier com.hubloo.runner --entitlements "$root/apps/mac/Runner.entitlements" \
  "$contents/Helpers/hubloo-runner"

# The helpers Sparkle installs updates with. Its XPC services serve sandboxed apps only, and ship
# without entitlements: they are signed like the rest.
sign "$sparkle/XPCServices/Installer.xpc"
sign "$sparkle/XPCServices/Downloader.xpc"
sign "$sparkle/Autoupdate"
sign "$sparkle/Updater.app"
sign "$contents/Frameworks/Sparkle.framework"

# The app keeps the entitlements of Xcode only: this drops the get-task-allow of a build signed to
# run locally, which notarization refuses.
# The expansion keeps bash 3.2, the one of macOS, from failing on an empty array under set -u.
sign ${entitlements[@]+"${entitlements[@]}"} "$app"

codesign --verify --deep --strict --verbose "$app"

for executable in "$contents/MacOS/Hubloo" "$contents/Helpers/hubloo" "$contents/Helpers/hubloo-runner" \
  "$sparkle/Sparkle"; do
  if [[ "$(lipo -archs "$executable")" != *arm64* ]]; then
    echo "error: $executable is not built for arm64" >&2
    exit 1
  fi
done
if ! codesign -d --entitlements - --xml "$contents/Helpers/hubloo-runner" 2>/dev/null | grep -q allow-jit; then
  echo "error: the runner lacks the allow-jit entitlement" >&2
  exit 1
fi
for code in "$app" "$contents/Helpers/hubloo" "$contents/Helpers/hubloo-runner" "$sparkle/Updater.app" \
  "$sparkle/XPCServices/Downloader.xpc" "$sparkle/XPCServices/Installer.xpc"; do
  if codesign -d --entitlements - --xml "$code" 2>/dev/null | grep -q get-task-allow; then
    echo "error: $code allows debugging (get-task-allow), which notarization refuses" >&2
    exit 1
  fi
done
# A restricted entitlement, the keychain group, needs the provisioning profile that grants it: macOS
# refuses to launch the app otherwise.
if plutil -extract keychain-access-groups raw "$work/entitlements.plist" >/dev/null 2>&1 &&
  [[ ! -f "$contents/embedded.provisionprofile" ]]; then
  echo "error: the app has a keychain group but no provisioning profile (PROVISIONING_PROFILE_SPECIFIER)" >&2
  exit 1
fi
echo "signed $app with ${identity/#-/an ad hoc signature}"
