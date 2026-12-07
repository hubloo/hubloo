#!/usr/bin/env bash
# Renders the cards of the conversation to light and dark PNGs, for the owner to check each element
# by eye: the fixtures of each element in swift/Features/Tests/ChatTests/Cards, <element>.json and
# <element>-<case>.json, with the files of their assets next to them, drawn after a message of the
# user and a tool row, one PNG per appearance in .build/card-shots. A fixture whose card waits also
# writes its answered card, and one whose card hosts a view its active card. A run of one element
# replaces the PNGs of that element alone.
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
mkdir -p "$out"
if [[ -n "$only" ]]; then
  rm -f "$out/$only"-*.png
else
  rm -f "$out"/*.png
fi

# The times of the fixtures are in UTC: the shots draw them the same on every Mac.
export TZ=UTC

HUBLOO_CARD_SHOTS_DIR="$out" HUBLOO_CARD_SHOTS_ONLY="$only" \
  scripts/swift-test.sh --jobs "$jobs" --filter CardShots -- swift/Features

echo "PNGs written to $out:"
ls -1 "$out"
