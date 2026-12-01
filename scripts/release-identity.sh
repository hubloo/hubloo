#!/usr/bin/env bash
# Prints the identity a piece of code is signed with, as codesign --sign takes it: the SHA-1 of its
# leaf certificate, which codesign finds in the keychains even when two certificates share a name,
# or - for code signed ad hoc or not at all.
#
#   scripts/release-identity.sh dist/Hubloo.app
set -euo pipefail

code="$1"
details="$(codesign -dvv "$code" 2>&1 || true)"
if ! grep -q '^Authority=' <<<"$details"; then
  echo -
  exit 0
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
codesign -d --extract-certificates="$work/certificate" "$code" 2>/dev/null
openssl x509 -inform der -in "$work/certificate0" -noout -fingerprint -sha1 | cut -d = -f 2 | tr -d :
