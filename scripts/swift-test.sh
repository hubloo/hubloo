#!/usr/bin/env bash
# Runs the tests of the Swift packages given side by side, and fails when any fails. Most of the
# time of a package goes to starting the toolchain and planning its build, which overlap here. The
# log of each package is printed whole once it is done, in the order given.
#
#   scripts/swift-test.sh swift/DesignSystem swift/Kit …
set -euo pipefail

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT

packages=("$@")
pids=()
for i in "${!packages[@]}"; do
  (cd "${packages[$i]}" && swift test) >"$logs/$i" 2>&1 &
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
