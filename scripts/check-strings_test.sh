#!/usr/bin/env bash
# Tests scripts/check-strings.sh and scripts/check-string-keys.sh in a repository of their own: a
# Swift target, its catalogs, and for the keys a derived data holding what a build of the app writes
# of its strings. A check that passed a catalog unchecked would show no failure.
#
#   scripts/check-strings_test.sh [test_name…]
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
target=swift/Pkg/Sources/Pkg

# catalog <table> <key>…: writes the catalog of a table of the target, each key translated.
catalog() {
  local table="$1" entries="" key
  shift
  for key in "$@"; do
    [[ -z "$entries" ]] || entries+=","
    entries+="\"$key\":{\"localizations\":{\"fr\":{\"stringUnit\":{\"state\":\"translated\",\"value\":\"fr $key\"}}}}"
  done
  printf '{"sourceLanguage":"en","strings":{%s},"version":"1.0"}\n' "$entries" >"$target/$table.xcstrings"
}

# code <line>…: writes the Swift source of the target.
code() {
  printf '%s\n' 'import Foundation' "$@" >"$target/Strings.swift"
}

# setup: a repository holding both scripts and a target whose code localizes "Hello", in its catalog.
setup() {
  cd "$root" && rm -rf repo && mkdir -p repo/scripts repo/apps/mac && cd repo
  cp "$scripts/check-strings.sh" "$scripts/check-string-keys.sh" scripts/
  mkdir -p "$target"
  code 'let hello = String(localized: "Hello", bundle: #bundle)'
  catalog Localizable Hello
}

# fails <message>: check-strings.sh fails and says message.
fails() {
  local out
  if out="$(scripts/check-strings.sh 2>&1)"; then
    echo "expected a failure saying: $1"
    return 1
  fi
  grep -qF -- "$1" <<<"$out" || {
    echo "expected: $1"
    echo "got:      $out"
    return 1
  }
}

test_an_empty_table_passes() {
  catalog CardImage
  scripts/check-strings.sh
}

test_a_key_of_a_table_no_code_uses_fails_naming_its_catalog() {
  catalog CardImage "Zoom in"
  fails "$target/CardImage.xcstrings: \"Zoom in\" is in the catalog but no longer localized in the code"
}

test_a_string_of_a_table_is_read_from_the_catalog_of_that_table() {
  code 'let hello = String(localized: "Hello", bundle: #bundle)' \
    'let zoom = String(localized: "Zoom in", table: "CardImage", bundle: #bundle)'
  catalog CardImage "Zoom in"
  scripts/check-strings.sh
}

test_a_resource_of_a_table_is_read_from_the_catalog_of_that_table() {
  code 'let hello = String(localized: "Hello", bundle: #bundle)' \
    'let zoom = LocalizedStringResource("Zoom in", table: "CardImage", bundle: #bundle).string(in: locale)'
  catalog CardImage "Zoom in"
  scripts/check-strings.sh
}

test_a_resource_of_a_table_missing_from_its_catalog_fails_naming_it() {
  code 'let hello = String(localized: "Hello", bundle: #bundle)' \
    'let zoom = LocalizedStringResource("Zoom in", table: "CardImage", bundle: #bundle).string(in: locale)'
  catalog CardImage
  fails "$target/CardImage.xcstrings: \"Zoom in\" is localized in the code but missing from the catalog"
}

test_a_string_of_a_table_missing_from_its_catalog_fails_naming_it() {
  code 'let hello = String(localized: "Hello", bundle: #bundle)' \
    'let zoom = String(localized: "Zoom in", table: "CardImage", bundle: #bundle)'
  catalog CardImage
  fails "$target/CardImage.xcstrings: \"Zoom in\" is localized in the code but missing from the catalog"
}

test_a_table_without_a_catalog_names_the_catalog_to_create() {
  code 'let hello = String(localized: "Hello", bundle: #bundle)' \
    'let peak = String(localized: "Peak", table: "CardChart", bundle: #bundle)'
  fails "$target/CardChart.xcstrings: \"Peak\" is localized in the code but missing from the catalog"
}

test_a_string_of_a_table_without_french_fails() {
  code 'let hello = String(localized: "Hello", bundle: #bundle)' \
    'let zoom = String(localized: "Zoom in", table: "CardImage", bundle: #bundle)'
  printf '{"sourceLanguage":"en","strings":{"Zoom in":{}},"version":"1.0"}\n' >"$target/CardImage.xcstrings"
  fails "$target/CardImage.xcstrings: \"Zoom in\" has no French translation"
}

# derived <table> <key>: a derived data whose build of the target wrote "Hello" in its catalog and key
# in table.
derived() {
  local objects=.build/mac/Build/Intermediates.noindex/Pkg.build/Debug/Pkg.build
  mkdir -p "$objects"
  printf '{"source":"%s","tables":{"Localizable":[{"key":"Hello"}],"%s":[{"key":"%s"}]},"version":1}\n' \
    "$PWD/$target/Strings.swift" "$1" "$2" >"$objects/Strings.stringsdata"
}

test_the_typed_keys_of_a_table_pass_as_its_catalog_writes_them() {
  catalog CardImage "%lld images"
  derived CardImage "%lld images"
  scripts/check-string-keys.sh .build/mac
}

test_a_typed_key_of_a_table_its_catalog_writes_otherwise_fails_naming_it() {
  catalog CardImage "%d images"
  derived CardImage "%lld images"
  local out
  if out="$(scripts/check-string-keys.sh .build/mac 2>&1)"; then
    echo "expected a failure"
    return 1
  fi
  grep -qF "$target/CardImage.xcstrings: the code looks up \"%lld images\"" <<<"$out" || {
    echo "got: $out"
    return 1
  }
}

tests=("$@")
if ((${#tests[@]} == 0)); then
  while read -r _ _ name; do
    if [[ "$name" == test_* ]]; then
      tests+=("$name")
    fi
  done < <(declare -F)
fi
failures=0
for name in "${tests[@]}"; do
  if out="$( (setup && "$name") 2>&1)"; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    sed 's/^/    /' <<<"$out"
    failures=$((failures + 1))
  fi
done
echo "${#tests[@]} tests, $failures failed"
((failures == 0))
