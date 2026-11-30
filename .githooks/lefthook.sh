#!/bin/sh
# Runs the git hook $1 of lefthook.yml with the arguments git gave it. With pnpm on the PATH (a
# clone, CI), lefthook runs it, as on any clone. Without it (a session of an environment of octo,
# whose PATH has octo but not the toolchain of the repository), octo runs it with the toolchain of
# the environment, and the commit waits until it ends. A check failing refuses the commit.
hook="$1"
shift
if command -v pnpm >/dev/null 2>&1; then
  exec pnpm exec lefthook run "$hook" "$@"
fi
if command -v octo >/dev/null 2>&1 && git config --get octo.token >/dev/null 2>&1; then
  if [ "$#" -gt 0 ]; then
    octo run "$hook" -- "$@"
  else
    octo run "$hook"
  fi
  code=$?
  # 5: the hook still runs in octo.
  while [ "$code" -eq 5 ]; do
    octo wait "$hook"
    code=$?
  done
  exit "$code"
fi
echo "$hook: pnpm is not on the PATH, and this is no environment of octo: install pnpm, then commit again" >&2
exit 1
