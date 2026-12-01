#!/usr/bin/env bash
# Packages the app into a compressed disk image holding the app and a link to /Applications, signed
# with the identity of the app unless it is ad hoc (a disk image carries no ad hoc signature).
#
#   scripts/release-dmg.sh dist/Hubloo.app dist/Hubloo-1.2.0.dmg [identity]
#
# Without an identity, the one the app is signed with.
set -euo pipefail

app="$1"
dmg="$2"
identity="${3:-}"
if [[ -z "$identity" ]]; then
  identity="$("$(dirname "$0")/release-identity.sh" "$app")"
fi

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/$(basename "$app")"
ln -s /Applications "$stage/Applications"

rm -f "$dmg"
hdiutil create -quiet -volname Hubloo -srcfolder "$stage" -fs APFS -format ULFO "$dmg"
if [[ "$identity" != - ]]; then
  codesign --force --sign "$identity" --timestamp "$dmg"
  codesign --verify --verbose=2 "$dmg"
fi
hdiutil verify -quiet "$dmg"
echo "packaged $dmg ($(du -h "$dmg" | cut -f 1))"
