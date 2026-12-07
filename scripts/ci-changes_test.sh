#!/usr/bin/env bash
# Tests scripts/ci-changes.sh in a repository of its own, against a fake gh, first on the PATH, that
# answers FAKE_SUCCESS as the last commit of main whose run succeeded, or fails with FAKE_GH_FAIL.
#
#   scripts/ci-changes_test.sh [test_name…]
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/ci-changes.sh"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
mkdir "$root/fakes"
cat >"$root/fakes/gh" <<'EOF'
#!/usr/bin/env bash
[[ -z "${FAKE_GH_FAIL:-}" ]] || exit 1
echo "${FAKE_SUCCESS:-}"
EOF
chmod +x "$root/fakes/gh"

every='go=true runner=true swift=true swift-generated=true features=true packages=true kit=true scripts=true'

# commit <file>…: writes each file and commits them, then prints the commit.
commit() {
  local file
  for file in "$@"; do
    mkdir -p "$(dirname "$file")"
    echo "$RANDOM" >>"$file"
  done
  git add -A
  git commit --quiet -m "change $*"
  git rev-parse HEAD
}

# setup: a repository of three commits on main: a start, a change to Kit, a change to Go.
setup() {
  cd "$root" && rm -rf repo && mkdir repo && cd repo
  git init --quiet --initial-branch main
  git config user.name test
  git config user.email test@example.com
  START="$(commit README.md go.mod swift/Kit/Sources/Kit/Store.swift)"
  KIT="$(commit swift/Kit/Sources/Kit/Store.swift)"
  GO="$(commit internal/session/session.go)"
}

# changes <event>: the outputs of the script for the event, on one line, at the attempt ATTEMPT (1
# by default).
changes() {
  local output
  output="$(mktemp)"
  EVENT="$1" RUN_ATTEMPT="${ATTEMPT:-1}" GITHUB_REPOSITORY=hubloo/hubloo GITHUB_OUTPUT="$output" \
    PATH="$root/fakes:$PATH" "$script" 2>/dev/null
  tr '\n' ' ' <"$output" | sed 's/ $//'
}

expect() {
  local got
  got="$(changes "$1")"
  [[ "$got" == "$2" ]] || {
    echo "expected: $2"
    echo "got:      $got"
    return 1
  }
}

test_push_compares_with_the_last_commit_whose_run_succeeded() {
  FAKE_SUCCESS="$KIT" expect push \
    'go=true runner=false swift=false swift-generated=false features=false packages=false kit=false scripts=false'
}

test_push_checks_again_what_a_run_that_failed_skipped() {
  # The run of KIT failed: the push of GO checks Kit as well.
  FAKE_SUCCESS="$START" expect push \
    'go=true runner=false swift=true swift-generated=false features=true packages=true kit=true scripts=false'
}

test_push_attempted_again_runs_every_job() {
  # The run of GO succeeded and is attempted again: it is the last commit that succeeded.
  FAKE_SUCCESS="$GO" ATTEMPT=2 expect push "$every"
}

test_push_attempted_once_skips_what_did_not_change() {
  FAKE_SUCCESS="$GO" expect push \
    'go=false runner=false swift=false swift-generated=false features=false packages=false kit=false scripts=false'
}

test_pull_request_attempted_again_runs_every_job() {
  git checkout --quiet -b feature "$START"
  commit scripts/release-publish.sh >/dev/null
  git checkout --quiet main
  git merge --quiet --no-ff -m merge feature
  ATTEMPT=3 expect pull_request "$every"
}

test_push_runs_every_job_without_a_run_that_succeeded() {
  FAKE_SUCCESS="" expect push "$every"
}

test_push_runs_every_job_when_github_does_not_answer() {
  FAKE_GH_FAIL=1 expect push "$every"
}

test_push_runs_every_job_when_the_commit_is_unknown() {
  FAKE_SUCCESS=0123456789abcdef0123456789abcdef01234567 expect push "$every"
}

test_push_runs_every_job_when_a_shared_file_changed() {
  commit Makefile >/dev/null
  FAKE_SUCCESS="$GO" expect push "$every"
}

test_pull_request_compares_with_the_base_it_merges_into() {
  git checkout --quiet -b feature "$START"
  commit scripts/release-publish.sh >/dev/null
  git checkout --quiet main
  git merge --quiet --no-ff -m merge feature
  FAKE_GH_FAIL=1 expect pull_request \
    'go=false runner=false swift=false swift-generated=false features=false packages=false kit=false scripts=true'
}

test_pull_request_tests_the_scripts_when_the_test_of_the_string_checks_changed() {
  git checkout --quiet -b feature "$START"
  commit scripts/check-strings_test.sh >/dev/null
  git checkout --quiet main
  git merge --quiet --no-ff -m merge feature
  FAKE_GH_FAIL=1 expect pull_request \
    'go=false runner=false swift=false swift-generated=false features=false packages=false kit=false scripts=true'
}

test_pull_request_checks_the_swift_jobs_when_their_environment_changed() {
  git checkout --quiet -b feature "$START"
  commit scripts/ci-env.sh >/dev/null
  git checkout --quiet main
  git merge --quiet --no-ff -m merge feature
  FAKE_GH_FAIL=1 expect pull_request \
    'go=false runner=false swift=true swift-generated=false features=true packages=true kit=true scripts=false'
}

test_a_manual_run_runs_every_job() {
  expect workflow_dispatch "$every"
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
