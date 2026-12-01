#!/usr/bin/env bash
# Writes the Sparkle feed of a release: one item, the disk image of the release, with the
# changelog as its notes. The app reads the feed of the latest GitHub release, so the newest item is
# the only one it needs. The disk image and the feed are both signed: the app requires both
# signatures (SURequireSignedFeed).
#
#   SPARKLE_ED_PRIVATE_KEY=… SIGN_UPDATE=…/sign_update \
#     scripts/release-appcast.sh dist/Hubloo-1.2.0.dmg 1.2.0 dist/CHANGELOG.md dist/appcast.xml
#
# Without SPARKLE_ED_PRIVATE_KEY neither carries an EdDSA signature, and the app refuses the feed:
# only a dry run goes without. SPARKLE_DOWNLOAD_URL is the folder the disk image is served from, for
# a feed hosted elsewhere than the GitHub releases of GITHUB_REPOSITORY.
set -euo pipefail

dmg="$1"
version="$2"
notes="$3"
out="$4"
repository="${GITHUB_REPOSITORY:-hubloo/hubloo}"
url="${SPARKLE_DOWNLOAD_URL:-https://github.com/$repository/releases/download/v$version}/$(basename "$dmg")"
length="$(stat -f %z "$dmg")"

signature=""
if [[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
  signature="$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "${SIGN_UPDATE:-sign_update}" --ed-key-file - -p "$dmg")"
  signature=" sparkle:edSignature=\"$signature\""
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
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/$repository/releases/tag/v$version</sparkle:fullReleaseNotesLink>
      <description sparkle:format="markdown"><![CDATA[$description]]></description>
      <enclosure url="$url" length="$length" type="application/octet-stream"$signature/>
    </item>
  </channel>
</rss>
EOF
xmllint --noout "$out"
if [[ -n "$signature" ]]; then
  # sign_update embeds the signature of the feed in it.
  printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "${SIGN_UPDATE:-sign_update}" --ed-key-file - "$out"
  xmllint --noout "$out"
fi
echo "wrote $out${signature:+, signed}"
