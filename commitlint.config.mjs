// Commit scopes.
//
// Structural scopes are computed from the repository layout, so they can never drift:
//   apps/<name>      -> "<name>"       Example: "feat(runner): drive a session through the SDK"
//   internal/<name>  -> "<name>"       Example: "feat(session): resume a session after a crash"
//   pkg/<name>       -> "pkg/<name>"   Example: "refactor(pkg/kit): type the config loader"
//   swift/<Name>     -> "<name>" in kebab-case   Example: "feat(design-system): add the row component"
// A new directory brings its scope with the commit that creates it.
import { readdirSync } from 'node:fs';

const dirs = (parent) => {
  try {
    return readdirSync(new URL(`./${parent}/`, import.meta.url), { withFileTypes: true })
      .filter((entry) => entry.isDirectory())
      .map((entry) => entry.name);
  } catch {
    return [];
  }
};

const kebab = (name) => name.replaceAll(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase();

const structural = [
  ...dirs('apps'),
  ...dirs('internal'),
  ...dirs('pkg').map((name) => `pkg/${name}`),
  ...dirs('swift').map(kebab),
];

const keywords = [
  'agents-md', // AGENTS.md and docs/conventions/. Example: "docs(agents-md): document the runner"
  'ci', // .github/workflows. Example: "ci(ci): test the swift packages"
  'deps', // dependency bumps. Example: "chore(deps): bump fx to 1.25"
  'docs', // documentation outside conventions. Example: "docs(docs): describe the protocol"
  'git', // .gitignore, .gitattributes. Example: "chore(git): ignore coverage output"
  'hooks', // git hooks: lefthook.yml, .githooks/. Example: "chore(hooks): lint go files on commit"
  'lint', // linter configuration. Example: "chore(lint): enable wrapcheck"
  'migration', // database migrations. Example: "feat(migration): create_sessions"
  'proto', // proto/, the schema of every message. Example: "feat(proto): add the session events"
  'release', // release tooling and changelog. Example: "chore(release): v0.1.0"
  'repo', // the repository as a whole (its first commit, cross-cutting files)
  'swift', // the Swift tooling across packages and apps. Example: "chore(swift): lint with swiftlint"
  'test', // cross-cutting test tooling. Example: "test(test): add a fake runner"
  'tooling', // Makefile, octopod.yaml, scripts, dev tooling. Example: "chore(tooling): add make generate"
];

// The fixup!, squash! and amend! commits git commit --fixup and --squash write, for git rebase
// --autosquash to fold into the commit they fix. The commit-msg hook accepts them; CI refuses them
// in the commits of a pull request, since a rebase merge would put them on main.
const autosquash = /^(amend|fixup|squash)!/;
const ci = Boolean(process.env.CI) && process.env.CI !== 'false';

const generated = [
  /^Merge (branch|commit|pull request|remote-tracking branch|tag) /,
  /^(Revert|Reapply) /,
];

export default {
  extends: ['@commitlint/config-conventional'],
  defaultIgnores: !ci,
  ignores: generated.map((pattern) => (message) => pattern.test(message)),
  plugins: [
    {
      rules: {
        'autosquash-folded': ({ header }) => [
          !autosquash.test(header ?? ''),
          'fold it into the commit it fixes before pushing: git rebase --autosquash, then git push --force-with-lease',
        ],
      },
    },
  ],
  rules: {
    'scope-enum': [2, 'always', [...new Set([...structural, ...keywords])]],
    'scope-empty': [2, 'never'],
    'body-max-line-length': [0, 'always', 100],
    'autosquash-folded': [ci ? 2 : 0, 'always'],
  },
};
