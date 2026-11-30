#!/bin/sh
# Installs lefthook's git hooks, run by pnpm install (postinstall).
#
# Nothing to install outside a git repository (an image built from the sources), nor where git
# runs the hooks of a folder of its own: octo points core.hooksPath at the .githooks of each
# worktree, whose shims call lefthook. A core.hooksPath left by husky is removed, for lefthook to
# install where git looks by default.
set -eu

git rev-parse --git-dir >/dev/null 2>&1 || exit 0

hooks=$(git config --get core.hooksPath || true)
case "$hooks" in
  '') ;;
  .husky*) git config --unset-all core.hooksPath ;;
  *) exit 0 ;;
esac

exec lefthook install
