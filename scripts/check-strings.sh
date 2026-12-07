#!/usr/bin/env bash
# Checks the string catalogs of the app against the code. Each Swift target that shows text keeps a
# Localizable.xcstrings next to its sources, in English, with a French translation, and may keep
# other tables beside it, as the design system keeps one per element of the cards: each catalog is
# compared with the table of its name the code localizes into (String(localized:table:bundle:),
# LocalizedStringResource(_:table:bundle:)).
# This fails when:
#
# - a string the code localizes is not in the catalog of its table, so French would show English;
#   a table without a catalog names the catalog to create;
# - a catalog holds a string the code no longer localizes into its table;
# - a string of a catalog has no French translation, or one left to review;
# - a plural lacks its "other" case.
#
# The strings are read from the code by xcstringstool, as Xcode reads them: Text, the SwiftUI views
# and modifiers that take a title, String(localized:) and LocalizedStringResource, one file per
# table. Its placeholders are not typed (%arg), so they are compared without their type.
#
#   scripts/check-strings.sh
set -euo pipefail

cd "$(dirname "$0")/.."

# The key of a string without the type of its placeholders: %lld, %@, %1$@ and %arg all read %@.
normalize() {
  sed -E 's/%([0-9]+\$)?(arg|ll[du]|l[du]|[duf@])/%@/g' | LC_ALL=C sort -u
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

status=0

# check <catalog> <keys of the code>: compares a catalog with the keys the code localizes into its
# table, then checks its translations.
check() {
  local catalog="$1" code="$2" key line
  jq -r '.strings | keys[]' "$catalog" | normalize >"$work/catalog"

  while IFS= read -r key; do
    echo "$catalog: \"$key\" is localized in the code but missing from the catalog" >&2
    status=1
  done < <(LC_ALL=C comm -23 "$code" "$work/catalog")
  while IFS= read -r key; do
    echo "$catalog: \"$key\" is in the catalog but no longer localized in the code" >&2
    status=1
  done < <(LC_ALL=C comm -13 "$code" "$work/catalog")

  # A translation is a string unit marked translated, or a plural (or device) variation whose every
  # case is one.
  while IFS= read -r key; do
    echo "$catalog: \"$key\" has no French translation" >&2
    status=1
  done < <(jq -r '
    def translated: (.stringUnit.state == "translated")
      or (.variations != null and ([.variations[][] | translated] | all));
    .strings | to_entries[]
    | select(.value.shouldTranslate != false)
    | select((.value.localizations.fr // {}) | translated | not)
    | .key' "$catalog")

  # A plural needs its "other" case in every language: it is the one used for any count the
  # language gives no case of its own.
  while IFS= read -r line; do
    echo "$catalog: $line has a plural without its \"other\" case" >&2
    status=1
  done < <(jq -r '
    .strings | to_entries[] | .key as $key
    | (.value.localizations // {}) | to_entries[]
    | select(.value.variations.plural != null and .value.variations.plural.other == null)
    | "\"\($key)\" (\(.key))"' "$catalog")
}

# Each folder holding a catalog is a target: its sources are read once, for all its tables.
while IFS= read -r target; do
  name="${target//\//_}"
  tables="$work/$name/tables"
  sources=()
  while IFS= read -r file; do
    sources+=("$file")
  done < <(find "$target" -name '*.swift' -not -path '*/gen/*' -not -path '*/.build/*' | LC_ALL=C sort)

  mkdir -p "$tables"
  if [[ ${#sources[@]} -gt 0 ]]; then
    # A failure stops the check. Of the warnings, only the one about a key that is not a literal is
    # expected: String(localized:) of a LocalizedStringResource, whose own literal is read.
    if ! xcrun xcstringstool extract --SwiftUI --modern-localizable-strings --output-format xcstrings \
      -o "$tables" "${sources[@]}" >"$work/$name/extract.log" 2>&1; then
      cat "$work/$name/extract.log" >&2
      exit 1
    fi
    if grep -E '(warning|error):' "$work/$name/extract.log" | grep -v 'with non-literal key' >&2; then
      status=1
    fi
  fi

  while IFS= read -r catalog; do
    table="$(basename "$catalog")"
    if [[ -f "$tables/$table" ]]; then
      jq -r '.strings | keys[]' "$tables/$table" | normalize >"$work/code"
    else
      : >"$work/code"
    fi
    check "$catalog" "$work/code"
  done < <(find "$target" -maxdepth 1 -name '*.xcstrings' | LC_ALL=C sort)

  # A table the code localizes into without a catalog of its name would show English.
  for extracted in "$tables"/*.xcstrings; do
    [[ -e "$extracted" ]] || continue
    catalog="$target/$(basename "$extracted")"
    [[ -f "$catalog" ]] && continue
    while IFS= read -r key; do
      echo "$catalog: \"$key\" is localized in the code but missing from the catalog" >&2
      status=1
    done < <(jq -r '.strings | keys[]' "$extracted" | normalize)
  done
done < <(find apps/mac swift -name '*.xcstrings' -not -path '*/.build/*' | sed 's|/[^/]*$||' | LC_ALL=C sort -u)

exit "$status"
