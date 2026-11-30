# Release

A tag `vX.Y.Z` on `main` releases that version: `.github/workflows/release.yml` builds the runner,
the service (darwin/arm64) and the app (Release), signs them with the Developer ID and the hardened
runtime, notarizes and staples the app, packages it into `Hubloo-X.Y.Z.dmg`, notarizes and staples
the disk image, writes the Sparkle feed and the changelog (git-cliff), and publishes them as the
GitHub release `vX.Y.Z`. Apple Silicon only.

```
git commit --allow-empty -m "chore(release): vX.Y.Z"   # through a pull request, like any commit
git tag vX.Y.Z <the commit on main> && git push origin vX.Y.Z
```

## Updates

- The app checks the feed of the latest release once a day, and from the menus ("Rechercher les
  mises à jour…"): `https://github.com/hubloo/hubloo/releases/latest/download/appcast.xml`.
- Sparkle reads the feed only when its EdDSA signature matches `SUPublicEDKey`, the build setting
  `SPARKLE_PUBLIC_ED_KEY` (`SURequireSignedFeed`), and installs an update only when the signature of
  the disk image matches too. A build without the key, any build but a release, never checks.
- The service is updated with the app: the new app embeds the new `hubloo` and `hubloo-runner`, and
  at its next launch registers the service again, since the build it embeds changed
  (`ServiceSetup`).

## The service of a development build

launchd checks the code of the service against what it pinned when the app registered it: an ad
hoc signed `Helpers/hubloo` is pinned by its code directory hash, so a rebuilt service only starts
once registered again, and launchd cannot repair that pin by itself. The app tells its build by the
code directory hashes of `Helpers/hubloo` and `Helpers/hubloo-runner` (`ServiceBuild`): after
`make mac`, the next launch of the app unregisters the job and registers it again.

The embedding phase writes each helper as a new file, never over the old one: the kernel keeps the
signature of a program it ran with its file, and kills it when the file holds another one. launchd
reports both failures as `OS_REASON_CODESIGNING` (`launchctl print gui/$UID/com.hubloo.service`,
`last exit reason`); `log show --last 5m --predicate 'process == "launchd"'` says which:
`Launch Constraint Violation` for a job not registered again, `embedded signature doesn't match
attached signature` for a helper written over.

Once launchd has refused the code of a job, it tries to repair the pin at each start, which never
works for ad hoc signed code: the job fails with `last exit code = 78: EX_CONFIG` (`Requesting
repair LWCR update`, then `Invalid or missing Program/ProgramArguments`), whatever is done to the
helper. A job booted out by hand (`launchctl bootout`) stays enabled for ServiceManagement but is
never started either. Only a new registration replaces such a job. The app registers the service
again (`ServiceMonitor`) when it goes silent and the helpers differ from the build registered, and
once per launch when a service it never heard from stays silent for about a minute; a service that
answered once and stalls is left alone, its sessions with it.

## Signing

| Code                    | Identifier           | Entitlements                                 |
| ----------------------- | -------------------- | -------------------------------------------- |
| `Hubloo.app`            | `com.hubloo.app`     | none                                         |
| `Helpers/hubloo`        | `com.hubloo.service` | none                                         |
| `Helpers/hubloo-runner` | `com.hubloo.runner`  | `allow-jit` (`apps/mac/Runner.entitlements`) |
| Sparkle and its helpers | their own            | none, as Sparkle ships them                  |

The runner is a Bun executable: under the hardened runtime without `allow-jit`, JavaScriptCore
falls back to its interpreter, tens of times slower. It needs no other exception: it loads no native
module and spawns Claude Code as a separate executable. `scripts/release-sign.sh` signs everything
from the inside out and refuses a build that is not arm64, lacks `allow-jit` on the runner, or
allows debugging anywhere.

## The workflow

- The `release` job builds and signs with a read-only token (`contents: read`, checkout without
  persisted credentials). Only the `publish` job may write (`contents: write`): it runs no code of
  the repository nor of its dependencies, it downloads what `release` built and runs
  `gh release create`.
- A tag releases only a commit of `main`: the run fails otherwise.
- The tools that run next to the secrets are pinned: Bun by `.bun-version` (shared with CI),
  XcodeGen, git-cliff, Sparkle's `sign_update` and Apple's Developer ID G2 certificate by their
  SHA-256 in `scripts/release-tools.sh`.
- Before building, the run checks that `SPARKLE_ED_PRIVATE_KEY` is the private key of
  `SPARKLE_PUBLIC_ED_KEY` (`scripts/release-sparkle-key.sh`).

## Secrets

The secrets and the variable belong to the GitHub environment `release`, which only `v*` tags may
use: a manual run never sees them. All or none: a run without any of them is a dry run, a run with
only some fails.

Create the environment once (Settings → Environments → New environment `release` → Deployment
branches and tags → Selected branches and tags → Add rule, ref type Tag, pattern `v*`), or:

```
gh api -X PUT repos/hubloo/hubloo/environments/release \
  -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
gh api -X POST repos/hubloo/hubloo/environments/release/deployment-branch-policies -f name='v*' -f type=tag
```

Every `gh secret set` and `gh variable set` below takes `--env release`.

Keep these secrets and the variable **only** in the `release` environment. A repository-level copy
of any of them reaches every run, manual runs from any branch included: delete it
(`gh secret delete <name>`, `gh variable delete SPARKLE_PUBLIC_ED_KEY`), and check that
`gh secret list` and `gh variable list` show none of them.

| Name                          | Kind     | What                                                         |
| ----------------------------- | -------- | ------------------------------------------------------------ |
| `MACOS_CERTIFICATE_P12`       | secret   | the Developer ID Application certificate and its key, base64 |
| `MACOS_CERTIFICATE_PASSWORD`  | secret   | the password of that `.p12`                                  |
| `MACOS_KEYCHAIN_PASSWORD`     | secret   | the password of the temporary keychain of the run            |
| `APPLE_TEAM_ID`               | secret   | the team of the certificate (10 characters)                  |
| `APP_STORE_CONNECT_KEY_ID`    | secret   | the id of the App Store Connect API key                      |
| `APP_STORE_CONNECT_ISSUER_ID` | secret   | the issuer of that key                                       |
| `APP_STORE_CONNECT_KEY_P8`    | secret   | the content of that key, `AuthKey_<id>.p8`                   |
| `SPARKLE_ED_PRIVATE_KEY`      | secret   | the private EdDSA key the updates are signed with            |
| `SPARKLE_PUBLIC_ED_KEY`       | variable | its public key, built into the app                           |

The public client id of the GitHub App, `HUBLOO_GITHUB_CLIENT_ID`, is a variable of the repository
rather than of the environment `release`, so the dry runs log in too, and a signed release fails
without it (docs/connectors.md).

How to produce them:

- **Certificate**: an Account Holder creates a "Developer ID Application" certificate (Xcode →
  Settings → Accounts → Manage Certificates → +, or developer.apple.com → Certificates), then
  exports it with its private key from Keychain Access as a `.p12` with a password:
  `base64 -i DeveloperID.p12 | gh secret set --env release MACOS_CERTIFICATE_P12`, and
  `gh secret set --env release MACOS_CERTIFICATE_PASSWORD`.
- **Keychain password**: any random string, `openssl rand -base64 32 | gh secret set --env release MACOS_KEYCHAIN_PASSWORD`.
- **Team**: developer.apple.com → Account → Membership details → Team ID,
  `gh secret set --env release APPLE_TEAM_ID`.
- **App Store Connect API key**: App Store Connect → Users and Access → Integrations → Team Keys →
  +, role Developer. Download `AuthKey_<id>.p8` (offered once), then
  `gh secret set --env release APP_STORE_CONNECT_KEY_P8 < AuthKey_<id>.p8`,
  `gh secret set --env release APP_STORE_CONNECT_KEY_ID` (the Key ID of the row) and
  `gh secret set --env release APP_STORE_CONNECT_ISSUER_ID` (the Issuer ID above the table).
- **Sparkle keys**: only with `bin/generate_keys` of Sparkle 2.10.1, the release pinned in
  `scripts/release-tools.sh` and the app: its private key is the base64 seed the workflow and
  `scripts/release-sparkle-key.sh` expect. `generate_keys` creates the pair in the login keychain
  and prints the public key, `gh variable set --env release SPARKLE_PUBLIC_ED_KEY --body "<public key>"`; then
  `generate_keys -x sparkle.key && gh secret set --env release SPARKLE_ED_PRIVATE_KEY < sparkle.key && rm sparkle.key`.
  Keep a copy of the private key in a password manager: without it, the installed apps accept no
  update.

## Dry runs

- In CI: run the workflow by hand (Actions → release → Run workflow, or
  `gh workflow run release.yml -f version=0.0.0`). It runs outside the environment, so without the
  secrets: the app is signed ad hoc, and notarization, the Sparkle signatures and publishing are
  skipped; the disk image, the feed and the changelog are kept as the artifact of the run.
- Locally: `make release-app` builds and signs ad hoc `dist/Hubloo.app`, `make dmg` packages it
  into `dist/Hubloo-0.0.0.dmg`. `VERSION=X.Y.Z` sets the version, `SIGN_IDENTITY` a Developer ID of
  the login keychain.
