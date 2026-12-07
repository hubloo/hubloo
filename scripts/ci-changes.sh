#!/usr/bin/env bash
# Tells which jobs of CI a change calls for: one name=true|false line per group of jobs, appended to
# $GITHUB_OUTPUT (printed without it). A pull request compares its merge commit with the base it
# merges into, its first parent. A push to main compares with the last commit of main whose run of
# CI succeeded: a job of a later run that failed, or never got a runner, runs again until a run
# succeeds, and a job it skips would have restored its cache exactly and saved nothing. Without that
# commit, on any other event, and when a run is attempted again (RUN_ATTEMPT above 1), every job
# runs: the commit of a run of main that succeeded is the last one that succeeded, so its own
# second attempt would compare it with itself and run nothing.
#
#   EVENT=pull_request|push|workflow_dispatch RUN_ATTEMPT=1 GITHUB_REPOSITORY=owner/name scripts/ci-changes.sh
#
# Run it at the root of the checkout; a push needs gh, with a token that reads the runs of Actions.
set -euo pipefail

all=true
files=""
event="${EVENT:-}"
if ((${RUN_ATTEMPT:-1} > 1)); then
  echo "attempt ${RUN_ATTEMPT} of the run: every job runs" >&2
  event=again
fi
case "$event" in
  pull_request)
    if files="$(git diff --name-only HEAD^1 HEAD)"; then
      all=false
    fi
    ;;
  push)
    base="$(gh run list --repo "${GITHUB_REPOSITORY:?}" --workflow ci --branch main --event push \
      --status success --limit 1 --json headSha --jq '.[0].headSha // empty')" || base=""
    if [[ "$base" =~ ^[0-9a-f]{40}$ ]] &&
      { git cat-file -e "$base^{commit}" 2>/dev/null || git fetch --quiet --no-tags --depth=1 origin "$base"; } &&
      files="$(git diff --name-only "$base" HEAD)"; then
      all=false
      echo "changes since $base, the last commit of main whose run succeeded" >&2
    else
      echo "no commit of main whose run succeeded to compare with: every job runs" >&2
    fi
    ;;
esac

shared='^(Makefile|\.github/workflows/ci\.yml|scripts/ci-(changes|swift-tools|mtimes)\.sh)$'
# changed <pattern>: whether a file the pattern matches changed, or a file every job reads.
changed() {
  $all || grep -qE "$1" <<<"$files" || grep -qE "$shared" <<<"$files"
}
output() {
  if changed "$2"; then echo "$1=true"; else echo "$1=false"; fi >>"${GITHUB_OUTPUT:-/dev/stdout}"
}
output go '\.go$|^(proto/|docs/api/|go\.mod$|go\.sum$|buf\.|\.golangci\.yml$|\.mockery\.yml$|scripts/coverage\.sh$)'
output runner '^(apps/runner/|proto/|buf\.|oxlint\.base\.mts$|package\.json$|pnpm-lock\.yaml$|pnpm-workspace\.yaml$|\.nvmrc$|\.bun-version$)'
# The app builds every Swift package.
output swift '^(apps/mac/|swift/|proto/|buf\.|\.swift-format$|\.swiftlint\.yml$|scripts/mac-embed-service\.sh$|scripts/check-strings\.sh$|scripts/check-string-keys\.sh$|scripts/ci-env\.sh$)'
output swift-generated '^(proto/|buf\.gen\.swift\.yaml$|scripts/ci-swift-tools\.sh$)'
# Features builds DesignSystem and Kit; the other packages build themselves only.
output features '^(swift/|proto/|buf\.|scripts/swift-test\.sh$|scripts/ci-env\.sh$)'
output packages '^(swift/(DesignSystem|Kit)/|apps/mac/(ServiceSetup|Notifications)/|proto/|buf\.|scripts/swift-test\.sh$|scripts/ci-env\.sh$)'
output kit '^(swift/Kit/|proto/|buf\.|scripts/ci-env\.sh$)'
# The tests of the scripts: the publication of a release and the checks of the string catalogs.
output scripts '^scripts/(release-|check-string)'
