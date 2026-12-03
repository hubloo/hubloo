#!/usr/bin/env bash
# Packages the service of a signed release app alone, for a Mac without a screen: the hubloo and
# the hubloo-runner the app embeds, as they are signed there, in a zip archive that holds nothing
# else, which notarytool takes as it is and hubloo update unpacks (docs/release.md).
#
#   scripts/release-service.sh dist/Hubloo.app dist/hubloo-service-1.2.0.zip
#
# It refuses binaries whose signature is broken, that are not the service and the runner, not
# built for Apple Silicon, or a runner without allow-jit.
set -euo pipefail

app="$1"
archive="$2"
helpers="$app/Contents/Helpers"

fail() {
  echo "error: $*" >&2
  exit 1
}

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

for binary in hubloo:com.hubloo.service hubloo-runner:com.hubloo.runner; do
  name="${binary%%:*}"
  identifier="${binary#*:}"
  [[ -f "$helpers/$name" ]] || fail "$helpers/$name is missing: make release-app builds the app"
  codesign --verify --strict "$helpers/$name" || fail "the signature of $name is broken"
  signed="$(codesign -dv "$helpers/$name" 2>&1 | sed -n 's/^Identifier=//p')"
  [[ "$signed" == "$identifier" ]] || fail "$name is signed as '$signed', not $identifier"
  [[ "$(lipo -archs "$helpers/$name")" == *arm64* ]] || fail "$name is not built for arm64"
  # A copy, never a link: the archive holds the bytes the app holds.
  cp "$helpers/$name" "$stage/$name"
done
codesign -d --entitlements - --xml "$stage/hubloo-runner" 2>/dev/null | grep -q allow-jit ||
  fail "the runner lacks the allow-jit entitlement"

# No resource fork, extended attribute, quarantine or ACL: the signatures are inside the binaries,
# and the archive holds the two files alone.
rm -f "$archive"
mkdir -p "$(dirname "$archive")"
ditto -c -k --norsrc --noextattr --noqtn --noacl "$stage" "$archive"
entries="$(zipinfo -1 "$archive" | sort | paste -s -d ' ' -)"
[[ "$entries" == "hubloo hubloo-runner" ]] || fail "$archive holds $entries"
echo "packaged $archive ($(du -h "$archive" | cut -f 1))"
