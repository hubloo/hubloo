#!/usr/bin/env bash
# Signs a release build of the app, from the innermost code out, with the hardened runtime: the
# service and the runner of Contents/Helpers, the helpers of Sparkle, Sparkle, then the app. Then
# checks the signature and that every executable is built for Apple Silicon.
#
#   scripts/release-sign.sh dist/Hubloo.app "Developer ID Application: … (TEAMID)"
#   scripts/release-sign.sh dist/Hubloo.app -        # ad hoc, for a dry run
#
# Xcode signed the build already; everything is signed again here so that each piece of code
# carries the same identity, a secure timestamp, and the entitlements it needs, as notarization
# requires.
set -euo pipefail

app="$1"
identity="${2:--}"
root="$(cd "$(dirname "$0")/.." && pwd)"
contents="$app/Contents"
sparkle="$contents/Frameworks/Sparkle.framework/Versions/B"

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

# The app needs no entitlement: this drops the get-task-allow of a build signed to run locally,
# which notarization refuses.
sign "$app"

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
echo "signed $app with ${identity/#-/an ad hoc signature}"
