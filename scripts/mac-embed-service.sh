#!/usr/bin/env bash
# Embeds the service and the runner of bin/ in the Mac app, signed with the identity of the app. The
# "Embed the service" phase of apps/mac/project.yml runs it, before Xcode signs the app around them;
# make mac builds bin/ first, and a build from Xcode alone embeds what bin/ holds.
#
# They go to Contents/Helpers: a place for nested code that codesign seals, apart from
# Contents/MacOS, where hubloo and the executable Hubloo would be one file on a case-insensitive
# disk. The service looks for the runner next to itself; the LaunchAgent starts it from there.
#
# Every file it reads or writes is declared in the phase: Xcode runs it again, and signs the app
# again, as soon as a binary changes.
set -euo pipefail

bin="$SRCROOT/../../bin"
contents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
for binary in hubloo hubloo-runner; do
  if [[ ! -x "$bin/$binary" ]]; then
    echo "error: bin/$binary is missing: run make build" >&2
    exit 1
  fi
done

# The binaries are signed in a temporary directory, then copied to the app: codesign writes a
# temporary file next to the one it signs, which the sandbox of the phase refuses in the app.
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$contents/Helpers" "$contents/Resources"
cp -f "$bin/hubloo" "$bin/hubloo-runner" "$staging/"

# The build of the service the app registers with launchd: it changes as soon as a binary does.
cat "$bin/hubloo" "$bin/hubloo-runner" | shasum -a 256 | cut -d ' ' -f 1 >"$contents/Resources/service-build"

if [[ "${CODE_SIGNING_ALLOWED:-YES}" == YES ]]; then
  identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
  options=(--force --sign "$identity")
  if [[ "$identity" == - ]]; then
    options+=(--timestamp=none)
  else
    options+=(--timestamp)
  fi
  if [[ "${ENABLE_HARDENED_RUNTIME:-NO}" == YES ]]; then
    options+=(--options runtime)
  fi
  codesign "${options[@]}" --identifier com.hubloo.service "$staging/hubloo"
  # The runner is a Bun executable: JavaScriptCore needs to write its compiled code.
  codesign "${options[@]}" --identifier com.hubloo.runner --entitlements "$SRCROOT/Runner.entitlements" \
    "$staging/hubloo-runner"
fi

cp -f "$staging/hubloo" "$staging/hubloo-runner" "$contents/Helpers/"
