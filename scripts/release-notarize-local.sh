#!/usr/bin/env bash
# Notarizes the app, the disk image or the archive of the service of make release-app, make dmg and
# make release-service with a keychain profile of notarytool, then checks that Gatekeeper accepts
# the app or the disk image; does nothing without a profile. The profile is
# NOTARY_PROFILE, else the HUBLOO_NOTARY_PROFILE of the Release build settings, which Xcode reads
# from apps/mac/Local.xcconfig as it reads any setting, comments and includes resolved.
# NOTARY_PROFILE=- notarizes nothing, whatever that file says: an ad hoc build cannot be notarized.
#
#   scripts/release-notarize-local.sh dist/Hubloo.app|dist/Hubloo-1.2.0.dmg|dist/hubloo-service-1.2.0.zip
set -euo pipefail

path="$1"
root="$(cd "$(dirname "$0")/.." && pwd)"
profile="${NOTARY_PROFILE:-}"
if [[ -z "$profile" ]]; then
  settings="$(xcodebuild -project "$root/apps/mac/Hubloo.xcodeproj" -scheme Hubloo -configuration Release \
    -showBuildSettings 2>/dev/null)"
  profile="$(sed -n 's/^ *HUBLOO_NOTARY_PROFILE = //p' <<<"$settings" | head -n 1)"
fi
if [[ -z "$profile" ]]; then
  echo "not notarized: no HUBLOO_NOTARY_PROFILE in apps/mac/Local.xcconfig"
  exit 0
fi
if [[ "$profile" == - ]]; then
  echo "not notarized: NOTARY_PROFILE=-"
  exit 0
fi

NOTARY_PROFILE="$profile" "$root/scripts/release-notarize.sh" "$path"
if [[ "$path" == *.app ]]; then
  spctl --assess --type execute --verbose=2 "$path"
elif [[ "$path" == *.zip ]]; then
  # Gatekeeper assesses apps and disk images, not the binaries of an archive.
  :
else
  spctl --assess --type open --context context:primary-signature --verbose=2 "$path"
fi
