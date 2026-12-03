#!/usr/bin/env bash
# The Go tests with the race detector and the coverage threshold of CI: 90 % of statements, the
# entry points (apps/*/main.go), the generated code (mocks, gen) and the test suites below left out;
# then the measures of speed, without the race detector.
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
  connector/connectortest
  history/historytest
  importer/importertest
  inspector/inspectortest
  workspace/workspacetest
  search/searchtest
  identity/identitytest
  executor/executortest
  directory/directorytest
  transport/transporttest
  pairing/pairingtest
  database/sqlite/sqlitetest
)
excluded="$(IFS='|' && echo "${suites[*]}")"

go test -race -covermode=atomic -coverprofile=coverage.out.raw ./...
grep -vE "/apps/[^/]+/main\.go:|/mocks/|/gen/|/internal/(${excluded})/[^/]+\.go:" coverage.out.raw >coverage.out
total="$(go tool cover -func=coverage.out | awk '/^total:/ { sub("%", "", $3); print $3 }')"
echo "coverage: ${total}% of statements (threshold ${threshold}%)"
awk -v total="$total" -v threshold="$threshold" 'BEGIN { exit !(total + 0 >= threshold) }' || {
  echo "coverage below ${threshold}%: test what the change added" >&2
  exit 1
}

# The measures of speed (`//go:build !race`): the race detector slows SQLite down tens of times.
go test -count=1 -run 'OnALarge(Index|Session)$' ./internal/item/... ./internal/search/... ./internal/session/...
