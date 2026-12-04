#!/usr/bin/env bash
# Runs a command of CI in an environment that stays the same from one run to the next: the user, its
# home and temporary directory, a fixed PATH, the language and the Xcode of the runner, then the
# NAME=value given before the command, as env takes them.
#
# The runner gives each step variables of its own: the run, the commit, the files of the step.
# SwiftPM keys the manifests it compiled on the whole environment but a few variables of terminals,
# and so does xcodebuild for the packages of the app: under the environment of the runner, a run
# never finds the manifests of the run before it, and compiles them all again.
#
#   scripts/ci-env.sh [NAME=value …] command …
set -euo pipefail

user="$(id -un)"
# The PATH holds the folders of the tools scripts/ci-swift-tools.sh installs: a folder it adds goes
# here too.
exec env -i HOME="$HOME" USER="$user" LOGNAME="$user" LANG=en_US.UTF-8 TMPDIR="${TMPDIR:-/tmp}" \
  PATH="$HOME/.local/opt/xcodegen/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  ${DEVELOPER_DIR:+DEVELOPER_DIR="$DEVELOPER_DIR"} \
  "$@"
