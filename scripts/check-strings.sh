#!/usr/bin/env bash
# Checks the string catalogs of the app against the code. Each Swift target that shows text keeps a
# Localizable.xcstrings next to its sources, in English, with a French translation. This fails when:
#
# - a string the code localizes is not in the catalog of its target, so French would show English;
# - the catalog holds a string the code no longer localizes;
# - a string of the catalog has no French translation, or one left to review;
# - a plural lacks its "other" case.
#
# The strings are read from the code by xcstringstool, as Xcode reads them: Text, the SwiftUI views
# and modifiers that take a title, String(localized:) and LocalizedStringResource. Its placeholders
# are not typed (%arg), so they are compared without their type.
#
#   scripts/check-strings.sh
set -euo pipefail

cd "$(dirname "$0")/.."

# The sources whose strings are not localized yet: they are left out until they are.
pending='^swift/Features/Sources/(Chat|Composer|Sidebar)/|^swift/Features/Sources/FeatureCore/(ManualOrdering|ModelNaming|ProjectIndex|SettingsSupport)\.swift$|^swift/Features/Sources/Shell/ShellCommands\.swift$|^swift/Features/Sources/SettingsScreen/SessionsSection\.swift$|^swift/DesignSystem/Sources/DesignSystem/(Metrics|Motion)\.swift$|^swift/DesignSystem/Sources/DesignSystem/Sidebar/(ProjectBlock|SessionBlock)\.swift$|^swift/DesignSystem/Sources/DesignSystem/Chat/(AgentMessage|AgentText|CodeBlock|UserBubble)\.swift$|^swift/DesignSystem/Sources/DesignSystem/(Lists|Selection|Transcript)/'

# The key of a string without the type of its placeholders: %lld, %@, %1$@ and %arg all read %@.
normalize() {
  sed -E 's/%([0-9]+\$)?(arg|ll[du]|l[du]|[duf@])/%@/g' | LC_ALL=C sort -u
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

status=0
while IFS= read -r catalog; do
  target="$(dirname "$catalog")"
  name="${target//\//_}"
  sources=()
  while IFS= read -r file; do
    [[ "$file" =~ $pending ]] || sources+=("$file")
  done < <(find "$target" -name '*.swift' -not -path '*/gen/*' -not -path '*/.build/*' | LC_ALL=C sort)

  mkdir -p "$work/$name"
  if [[ ${#sources[@]} -gt 0 ]]; then
    # A failure stops the check. Of the warnings, only the one about a key that is not a literal is
    # expected: String(localized:) of a LocalizedStringResource, whose own literal is read.
    if ! xcrun xcstringstool extract --SwiftUI --modern-localizable-strings --output-format xcstrings \
      -o "$work/$name" "${sources[@]}" >"$work/$name/extract.log" 2>&1; then
      cat "$work/$name/extract.log" >&2
      exit 1
    fi
    if grep -E '(warning|error):' "$work/$name/extract.log" | grep -v 'with non-literal key' >&2; then
      status=1
    fi
  fi
  if [[ -f "$work/$name/Localizable.xcstrings" ]]; then
    jq -r '.strings | keys[]' "$work/$name/Localizable.xcstrings" | normalize >"$work/$name/code"
  else
    : >"$work/$name/code"
  fi
  jq -r '.strings | keys[]' "$catalog" | normalize >"$work/$name/catalog"

  while IFS= read -r key; do
    echo "$catalog: \"$key\" is localized in the code but missing from the catalog" >&2
    status=1
  done < <(LC_ALL=C comm -23 "$work/$name/code" "$work/$name/catalog")
  # A pending source may still hold strings of the catalog, so none is reported unused meanwhile.
  if ! find "$target" -name '*.swift' -not -path '*/.build/*' | grep -qE "$pending"; then
    while IFS= read -r key; do
      echo "$catalog: \"$key\" is in the catalog but no longer localized in the code" >&2
      status=1
    done < <(LC_ALL=C comm -13 "$work/$name/code" "$work/$name/catalog")
  fi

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
done < <(find apps/mac swift -name Localizable.xcstrings -not -path '*/.build/*' | LC_ALL=C sort)

exit "$status"
