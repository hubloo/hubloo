#!/usr/bin/env bash
# Checks the keys the compiler wrote for the strings of the app against the string catalogs. The
# compiler types the placeholders of a key from what the code interpolates (%lld for an Int, %d for
# an Int32, %@ for a String), and the app looks the string up by that exact key: a catalog that
# writes it %lld while the code interpolates an Int32 leaves the string in English.
# scripts/check-strings.sh cannot see the types, so this reads the .stringsdata files a build of the
# app leaves in its derived data, and fails when a key of the code is not, exactly, in the catalog of
# its target.
#
#   scripts/check-string-keys.sh .build/mac
set -euo pipefail

cd "$(dirname "$0")/.."
derived="${1:?usage: scripts/check-string-keys.sh <derived data of the app>}"
intermediates="$derived/Build/Intermediates.noindex"
if [[ ! -d "$intermediates" ]]; then
  echo "no build in $derived: build the app first (make mac-debug)" >&2
  exit 1
fi

# objects prints the folder of the objects of the target a catalog belongs to, as Xcode names it:
# <package>.build/<configuration>/<target>.build for a package, Hubloo.build/… for the app.
objects() {
  local catalog="$1" package target
  case "$catalog" in
    apps/mac/Sources/*) package=Hubloo target=Hubloo ;;
    apps/mac/*/Sources/*) package="$(cut -d/ -f3 <<<"$catalog")" target="$(cut -d/ -f5 <<<"$catalog")" ;;
    swift/*/Sources/*) package="$(cut -d/ -f2 <<<"$catalog")" target="$(cut -d/ -f4 <<<"$catalog")" ;;
    *) return 1 ;;
  esac
  find "$intermediates/$package.build" -maxdepth 2 -type d -name "$target.build" 2>/dev/null
}

status=0
while IFS= read -r catalog; do
  folders="$(objects "$catalog")"
  if [[ -z "$folders" ]]; then
    echo "$catalog: no objects of its target in $derived" >&2
    status=1
    continue
  fi
  catalogKeys="$(jq -r '.strings | keys[]' "$catalog" | LC_ALL=C sort -u)"
  # The metadata of the App Shortcuts is not a string of the code, and the file of a source since
  # removed may linger in a derived data restored from a cache.
  codeKeys="$(
    find $folders -name '*.stringsdata' -not -name 'ExtractedAppShortcutsMetadata.stringsdata' \
      -exec jq -r '.source as $source | .tables.Localizable[]? | [$source, .key] | @tsv' {} + |
      while IFS=$'\t' read -r source key; do
        if [[ -f "$source" ]]; then printf '%s\n' "$key"; fi
      done | LC_ALL=C sort -u
  )"
  while IFS= read -r key; do
    [[ -z "$key" ]] && continue
    echo "$catalog: the code looks up \"$key\", which the catalog does not hold as is" >&2
    status=1
  done < <(LC_ALL=C comm -23 <(printf '%s\n' "$codeKeys") <(printf '%s\n' "$catalogKeys"))
done < <(find apps/mac swift -name Localizable.xcstrings -not -path '*/.build/*' | LC_ALL=C sort)

exit "$status"
