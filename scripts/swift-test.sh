#!/usr/bin/env bash
# Runs the tests of the Swift packages given side by side, and fails when any fails. Most of the
# time of a package goes to starting the toolchain and planning its build, which overlap here. The
# log of each package is printed whole once it is done, in the order given; a single package
# prints as it goes.
#
#   scripts/swift-test.sh [flags of swift test …] -- swift/DesignSystem swift/Kit …
set -euo pipefail

flags=()
while [[ $# -gt 0 && "$1" != -- ]]; do
  flags+=("$1")
  shift
done
[[ $# -gt 0 ]] && shift
packages=("$@")
if [[ ${#packages[@]} -eq 0 ]]; then
  echo "usage: scripts/swift-test.sh [flags of swift test …] -- package …" >&2
  exit 1
fi

if [[ ${#packages[@]} -eq 1 ]]; then
  cd "${packages[0]}"
  exec swift test ${flags[@]+"${flags[@]}"}
fi

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

pids=()
for i in "${!packages[@]}"; do
  (cd "${packages[$i]}" && swift test ${flags[@]+"${flags[@]}"}) >"$logs/$i" 2>&1 &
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
