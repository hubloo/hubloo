#!/usr/bin/env bash
# Notarizes the app or the disk image with the App Store Connect API key of the environment, waits
# for Apple's verdict, then staples the ticket so Gatekeeper accepts it offline.
#
#   APP_STORE_CONNECT_KEY_ID=… APP_STORE_CONNECT_ISSUER_ID=… APP_STORE_CONNECT_KEY_P8=… \
#     scripts/release-notarize.sh dist/Hubloo.app|dist/Hubloo-1.2.0.dmg
#
# The release workflow runs it; it prints Apple's log when the submission is refused.
set -euo pipefail

path="$1"
: "${APP_STORE_CONNECT_KEY_ID:?}" "${APP_STORE_CONNECT_ISSUER_ID:?}" "${APP_STORE_CONNECT_KEY_P8:?}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
key="$work/AuthKey.p8"
(umask 077 && printf '%s\n' "$APP_STORE_CONNECT_KEY_P8" >"$key")

# notarytool takes a zip, a disk image or a package: an app is zipped first.
submission="$path"
if [[ "$path" == *.app ]]; then
  submission="$work/$(basename "$path" .app).zip"
  ditto -c -k --keepParent "$path" "$submission"
fi

auth=(--key "$key" --key-id "$APP_STORE_CONNECT_KEY_ID" --issuer "$APP_STORE_CONNECT_ISSUER_ID")
result="$work/result.json"
# notarytool exits non-zero for a refused submission too: its verdict is read from the result, and
# only a submission that never got an id fails here.
xcrun notarytool submit "$submission" "${auth[@]}" --wait --timeout 30m --output-format json >"$result" || true
cat "$result"
if ! id="$(plutil -extract id raw "$result" 2>/dev/null)"; then
  echo "error: notarytool submitted nothing for $path" >&2
  exit 1
fi
status="$(plutil -extract status raw "$result" 2>/dev/null || echo unknown)"
if [[ "$status" != Accepted ]]; then
  xcrun notarytool log "$id" "${auth[@]}" || true
  echo "error: notarization of $path ended $status" >&2
  exit 1
fi

xcrun stapler staple "$path"
xcrun stapler validate "$path"
