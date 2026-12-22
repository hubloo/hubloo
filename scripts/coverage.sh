#!/usr/bin/env bash
# The Go tests with the race detector and the coverage threshold of CI: 90 % of statements, the
# entry points (apps/*/main.go), the generated code (mocks, gen) and the test suites below left out;
# then the measures of speed, without the race detector.
#
#   scripts/coverage.sh                 all of it, as make test-go runs it
#   scripts/coverage.sh race N/M        the race tests of the Nth of M shards of the packages, their
#                                       profile in coverage.out.raw: CI runs the shards side by side
#   scripts/coverage.sh check PROFILE…  the threshold over the profiles of every shard
#   scripts/coverage.sh speed           the measures of speed
set -euo pipefail

threshold=90
# The contract suites, run by the tests of each implementation, and the database of the SQLite
# tests. A new suite is added here and in docs/conventions/testing.md.
suites=(
  keystore/keystoretest
  serverkey/serverkeytest
  user/usertest
  session/sessiontest
  item/itemtest
  event/eventtest
  store/storetest
  project/projecttest
  command/commandtest
  menu/menutest
  card/cardtest
  task/tasktest
  taskrun/taskruntest
  connector/connectortest
  history/historytest
  importer/importertest
  inspector/inspectortest
  workspace/workspacetest
  worksite/worksitetest
  search/searchtest
  identity/identitytest
  executor/executortest
  directory/directorytest
  transport/transporttest
  pairing/pairingtest
  database/sqlite/sqlitetest
)

# race <package>…: the tests of the packages with the race detector, their profile in
# coverage.out.raw. go vet stays out: make lint-go runs its analyzers, those go test would run among
# them, over every package and its tests.
race() {
  go test -race -vet=off -covermode=atomic -coverprofile=coverage.out.raw "$@"
}

# shard <n> <m>: the packages of the nth of m shards, those whose import path hashes (cksum) to it.
# The shard of a package follows from its path alone: a package added or removed leaves the others
# in their shards, and their results in the caches of their shards.
shard() {
  local n="$1" m="$2" package sum
  while IFS= read -r package; do
    read -r sum _ < <(printf '%s' "$package" | cksum)
    if ((sum % m == n - 1)); then echo "$package"; fi
  done < <(go list ./...)
}

# check <profile>…: the share of the statements the profiles cover, against the threshold.
check() {
  local excluded total
  excluded="$(IFS='|' && echo "${suites[*]}")"
  {
    echo "mode: atomic"
    grep -hv '^mode:' "$@"
  } | grep -vE "/apps/[^/]+/main\.go:|/mocks/|/gen/|/internal/(${excluded})/[^/]+\.go:" >coverage.out
  total="$(go tool cover -func=coverage.out | awk '/^total:/ { sub("%", "", $3); print $3 }')"
  echo "coverage: ${total}% of statements (threshold ${threshold}%)"
  awk -v total="$total" -v threshold="$threshold" 'BEGIN { exit !(total + 0 >= threshold) }' || {
    echo "coverage below ${threshold}%: test what the change added" >&2
    exit 1
  }
}

# speed: the measures of speed (`//go:build !race`), which the race detector would slow down tens of
# times along with SQLite. go vet stays out, as in race.
speed() {
  go test -vet=off -count=1 -run 'OnALarge(Index|Session)$' ./internal/item/... ./internal/search/... ./internal/session/...
}

usage() {
  echo "usage: $0 [race N/M | check PROFILE... | speed]" >&2
  exit 2
}

case "${1:-}" in
  "")
    race ./...
    check coverage.out.raw
    speed
    ;;
  race)
    if ! [[ "${2:-}" =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] || ((BASH_REMATCH[1] > BASH_REMATCH[2])); then
      usage
    fi
    packages=()
    while IFS= read -r package; do packages+=("$package"); done < <(shard "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}")
    race "${packages[@]}"
    ;;
  check)
    (($# > 1)) || usage
    shift
    check "$@"
    ;;
  speed) speed ;;
  *) usage ;;
esac
