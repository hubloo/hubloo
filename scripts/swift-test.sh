#!/usr/bin/env bash
# Runs the tests of the Swift packages given side by side, and fails when any fails. Most of the
# time of a package goes to starting the toolchain and planning its build, which overlap here. The
# log of each package is printed whole once it is done, in the order given; a single package
# prints as it goes.
#
# The packages listed in SWIFT_BUILD_PACKAGES build with Swift Build, which compiles their string
# catalogs as Xcode does: the native build of SwiftPM copies a catalog as it is, so its tests would
# only ever read the English of the code.
#
# SWIFT_TEST_GROUPS=n builds each package once, then runs its XCTest classes in n processes, dealt
# in turn, side by side with its Swift Testing tests: swift test runs XCTest, then Swift Testing,
# one class after the other, while the window suites of XCTest each keep one core busy.
#
#   SWIFT_BUILD_PACKAGES="swift/DesignSystem" scripts/swift-test.sh [flags of swift test …] -- swift/DesignSystem swift/Kit …
set -euo pipefail

flags=()
while [[ $# -gt 0 && "$1" != -- ]]; do
  flags+=("$1")
  shift
done
[[ $# -gt 0 ]] && shift
packages=("$@")

# timed <log> <command…>: runs the command into the log, then writes there how it ended, and when.
timed() {
  local log="$1" start=$SECONDS status=0 result=passed
  shift
  "$@" >"$log" 2>&1 || status=$?
  ((status == 0)) || result=failed
  echo "=== ${log##*/}: $result in $((SECONDS - start)) s" >>"$log"
  return "$status"
}

# test runs the tests of one package, from its directory.
test() {
  local options=()
  [[ " ${SWIFT_BUILD_PACKAGES:-} " == *" $1 "* ]] && options=(--build-system swiftbuild)
  options+=(${flags[@]+"${flags[@]}"})
  cd "$1"
  local groups="${SWIFT_TEST_GROUPS:-0}"
  if ((groups < 1)); then
    swift test ${options[@]+"${options[@]}"}
    return
  fi

  swift build --build-tests ${options[@]+"${options[@]}"}
  # The runs build nothing: with --skip-build, SwiftPM only writes the description of the build again
  # (debug.yaml, description.json, output-file-map.json), with the same content, which --ignore-lock
  # lets them do side by side, rather than each waiting for the others to release the lock SwiftPM
  # holds on .build.
  local run=(swift test --skip-build --ignore-lock) runs pids=() status=0 listed classes=() class group pattern i
  runs="$(mktemp -d)"
  timed "$runs/swift-testing" "${run[@]}" --disable-xctest ${options[@]+"${options[@]}"} &
  pids+=("$!")
  # The XCTest classes, Module.Class, from the tests listed as Module.Class/test. A package whose
  # list fails, or holds no XCTest class, fails rather than run none of its XCTest tests.
  if listed="$(swift test list --skip-build --ignore-lock --disable-swift-testing ${options[@]+"${options[@]}"})"; then
    while IFS= read -r class; do
      [[ -z "$class" ]] || classes+=("$class")
    done <<<"$(sed -n 's|/.*||p' <<<"$listed" | sort -u)"
  else
    echo "=== the XCTest classes of $1 could not be listed" >&2
  fi
  if ((${#classes[@]} == 0)); then
    echo "=== no XCTest class listed in $1: SWIFT_TEST_GROUPS runs XCTest classes" >&2
    status=1
  fi
  for ((group = 0; group < groups; group++)); do
    pattern=""
    for ((i = group; i < ${#classes[@]}; i += groups)); do
      pattern+="${pattern:+|}${classes[i]//./\\.}"
    done
    [[ -n "$pattern" ]] || continue
    timed "$runs/xctest-$group" "${run[@]}" --disable-swift-testing --filter "^($pattern)/" \
      ${options[@]+"${options[@]}"} &
    pids+=("$!")
  done
  for i in "${pids[@]}"; do
    wait "$i" || status=1
  done
  cat "$runs"/*
  rm -rf "$runs"
  return "$status"
}
if [[ ${#packages[@]} -eq 0 ]]; then
  echo "usage: scripts/swift-test.sh [flags of swift test …] -- package …" >&2
  exit 1
fi

if [[ ${#packages[@]} -eq 1 ]]; then
  test "${packages[0]}"
  exit
fi

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

pids=()
for i in "${!packages[@]}"; do
  (test "${packages[$i]}") >"$logs/$i" 2>&1 &
  pids+=("$!")
done

status=0
for i in "${!packages[@]}"; do
  if wait "${pids[$i]}"; then
    result=passed
  else
    result=failed
    status=1
  fi
  echo "=== ${packages[$i]}: $result"
  cat "$logs/$i"
done
exit "$status"
