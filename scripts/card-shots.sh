#!/usr/bin/env bash
# Renders the cards of the conversation to light and dark PNGs, for the owner to check each element
# by eye: one fixture per element in swift/Features/Tests/ChatTests/Cards, one PNG per appearance in
# .build/card-shots. A fixture whose card waits also writes its answered card.
#
#   scripts/card-shots.sh all [jobs]          every element
#   scripts/card-shots.sh timeline [jobs]     one element, by the name of its fixture
set -euo pipefail

only="${1:?usage: card-shots.sh <element|all> [jobs]}"
jobs="${2:-8}"
[[ "$only" == all ]] && only=""

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

out="$root/.build/card-shots"
rm -rf "$out"
mkdir -p "$out"

HUBLOO_CARD_SHOTS_DIR="$out" HUBLOO_CARD_SHOTS_ONLY="$only" \
  scripts/swift-test.sh --jobs "$jobs" --filter CardShots -- swift/Features

echo "PNGs written to $out:"
ls -1 "$out"
