# Git

## Branches

`feat|fix|chore|refactor|test|docs/<kebab-case>`, from an up-to-date `main`. Worktrees live in
`.worktrees/`.

## Commits

- Conventional commits, enforced by commitlint: `type(scope): subject`.
- A scope is mandatory. Structural scopes come from the directories (`apps/<name>` → `<name>`,
  `internal/<name>` → `<name>`, `pkg/<name>` → `pkg/<name>`, `swift/<Name>` → its kebab-case);
  keywords are listed and commented in `commitlint.config.mjs`.
- Subject in English, imperative mood, lowercase, no trailing period.
- One concern per commit; generated files (mocks, generated code) go in their own commit.
- Review feedback is folded into the commit it fixes: `git commit --fixup <sha>`, then
  `git rebase --autosquash origin/main`, then `git push --force-with-lease` (never on `main`).
- `main` has a linear history (rebase merges only).

## Pull requests

- Every change reaches `main` through a pull request, merged by rebase once CI is green; the branch
  is deleted afterwards.
- The description says what changes and why, and how it was tested.

## Never

- Force-push `main`.
- Mention Claude or any AI in commits, PR titles and descriptions, or code.
- Commit `docs/superpowers/` or `.superpowers/`.

## Changelog

git-cliff (`cliff.toml`, grouped by scope). Releases are tagged `vX.Y.Z` with
`chore(release): vX.Y.Z`.
