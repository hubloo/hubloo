#!/usr/bin/env bash
# Writes the Sparkle feed of a release: one item, the disk image of the release, with the
# changelog as its notes. Sparkle offers the newest item only, so the feed holds no other. The disk
# image and the feed are both signed: the app requires both signatures (SURequireSignedFeed).
#
#   SPARKLE_ED_PRIVATE_KEY=… SIGN_UPDATE=…/sign_update \
#     scripts/release-appcast.sh dist/Hubloo-1.2.0.dmg 1.2.0 dist/CHANGELOG.md dist/appcast.xml
#   SPARKLE_KEY_ACCOUNT=ed25519 SPARKLE_DOWNLOAD_URL=https://updates.example.com \
#     scripts/release-appcast.sh dist/Hubloo-1.2.0.dmg 1.2.0 dist/CHANGELOG.md dist/appcast.xml
#
# The private EdDSA key is SPARKLE_ED_PRIVATE_KEY, the base64 seed generate_keys -x exports, or else
# the item generate_keys wrote in the login keychain, under the account SPARKLE_KEY_ACCOUNT. Without
# either, neither file carries an EdDSA signature, and the app refuses the feed: only a dry run goes
# without. SPARKLE_DOWNLOAD_URL is the folder the disk image is served from, for a feed hosted
# elsewhere than the GitHub releases of GITHUB_REPOSITORY; such a feed links to no release notes.
set -euo pipefail

# The private key moves to a variable of this shell, out of the environment of every tool the
# script runs: sign_update alone reads it, on its standard input.
private_key="${SPARKLE_ED_PRIVATE_KEY:-}"
unset SPARKLE_ED_PRIVATE_KEY

dmg="$1"
version="$2"
notes="$3"
out="$4"
repository="${GITHUB_REPOSITORY:-hubloo/hubloo}"
url="${SPARKLE_DOWNLOAD_URL:-https://github.com/$repository/releases/download/v$version}/$(basename "$dmg")"
length="$(stat -f %z "$dmg")"

# sign file [-p]: signs the file, printing the signature with -p, embedding it in a feed without.
# The key never reaches a file nor a command line.
sign() {
  if [[ -n "$private_key" ]]; then
    printf '%s' "$private_key" | "${SIGN_UPDATE:-sign_update}" --ed-key-file - "$@"
  else
    "${SIGN_UPDATE:-sign_update}" --account "$SPARKLE_KEY_ACCOUNT" "$@"
  fi
}

signature=""
if [[ -n "$private_key" || -n "${SPARKLE_KEY_ACCOUNT:-}" ]]; then
  signature=" sparkle:edSignature=\"$(sign -p "$dmg")\""
fi

notes_link=""
if [[ -z "${SPARKLE_DOWNLOAD_URL:-}" ]]; then
  notes_link="
      <sparkle:fullReleaseNotesLink>https://github.com/$repository/releases/tag/v$version</sparkle:fullReleaseNotesLink>"
fi

# The notes go in a CDATA section, which cannot hold its own terminator.
description="$(sed 's/]]>/]]]]><![CDATA[>/g' "$notes")"

cat >"$out" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Hubloo</title>
    <link>https://github.com/$repository/releases</link>
    <item>
      <title>$version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$version</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>$notes_link
      <description sparkle:format="markdown"><![CDATA[$description]]></description>
      <enclosure url="$url" length="$length" type="application/octet-stream"$signature/>
    </item>
  </channel>
</rss>
EOF
xmllint --noout "$out"
if [[ -n "$signature" ]]; then
  # sign_update embeds the signature of the feed in it.
  sign "$out"
  xmllint --noout "$out"
fi
echo "wrote $out${signature:+, signed}"
