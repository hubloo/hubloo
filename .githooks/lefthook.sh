#!/bin/sh
# Runs the git hook $1 of lefthook.yml with the arguments git gave it, through the lefthook pnpm
# installed. A check failing refuses the commit.
hook="$1"
shift
if command -v pnpm >/dev/null 2>&1; then
  exec pnpm exec lefthook run "$hook" "$@"
fi
echo "$hook: pnpm is not on the PATH: install pnpm, then commit again" >&2
exit 1
