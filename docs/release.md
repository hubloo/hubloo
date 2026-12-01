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
- Sparkle checks that signature before it unpacks the disk image (`SUVerifyUpdateBeforeExtraction`),
  so an archive nobody signed is never opened.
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

### The keychain entitlement, not wired yet

The secrets of the user, the GitHub token among them, are synchronizable items of the data
protection keychain (`KeychainSecretStore` in `swift/Kit`), so the iCloud Keychain shares them
between the Macs of the user: a GitHub login made on one serves them all, and disconnecting removes
the token everywhere. Without an application identifier and a keychain access group, that keychain
finds nothing on a read but answers `errSecMissingEntitlement` (-34018) to every write and delete.
At launch the app probes it by deleting an item that never exists, which reads and destroys
nothing (`chooseSecretStore`): -34018 sends the secrets to the login keychain of the Mac, unsynced;
a login keychain that fails that probe too leaves them in memory for one launch; any other answer,
as `errSecInteractionNotAllowed` before the first unlock, keeps the iCloud Keychain. A fallback is
logged (subsystem `com.hubloo.kit`, category `secrets`), never with a secret. A secret written to
the login keychain is not moved to the iCloud Keychain once the entitlement comes: the user logs in
again.

An item of the login keychain trusts the signature of the app that wrote it. An ad hoc signature
changes at every build, so the next build would have macOS ask "Hubloo wants to use your
confidential information" for every secret. The store never lets it ask: its queries of the login
keychain fail instead of prompting (`kSecUseAuthenticationUIFail`), and a secret another build wrote
reads as missing, with a warning in the log. That build may still update the item, though it cannot
read the new value back, but may neither delete it (`errSecInvalidOwnerEdit`) nor add another, so
every save and every removal reads the item first: an item it cannot read fails the change with
`SecretStoreError.ownedByAnotherBuild` rather than passing for a success. A locked login keychain
withholds the items of this build the same way, yet lets them be deleted: before deleting an item it
cannot read, the store checks that the keychain is unlocked, and while it is locked the change fails
with `errSecInteractionNotAllowed`, deleting nothing. The way out is to remove the
`com.hubloo.secrets` items in Keychain Access, then to enter the API key and log in to GitHub again.
A build signed with a team (Apple Development or Developer ID) keeps a stable signature and keeps
its secrets.

For the release to sync the secrets, `Hubloo.app` (and only it: the service and the runner never
touch the keychain) needs:

- the entitlements of `apps/mac/Hubloo.entitlements` (its keychain access group is
  `$(TeamIdentifierPrefix)com.hubloo`, shared by the secrets and the key of the cache), passed to
  `codesign --entitlements` for `Hubloo.app` in `scripts/release-sign.sh`, with the identifiers of
  the team filled in:

  | Entitlement                           | Value                      |
  | ------------------------------------- | -------------------------- |
  | `com.apple.application-identifier`    | `<TEAM_ID>.com.hubloo.app` |
  | `com.apple.developer.team-identifier` | `<TEAM_ID>`                |
  | `keychain-access-groups`              | `[<TEAM_ID>.com.hubloo]`   |

- a Developer ID provisioning profile, since those entitlements are restricted: without the profile
  macOS refuses to launch the app. On developer.apple.com, Certificates, Identifiers & Profiles:
  an explicit App ID `com.hubloo.app` (Identifiers → +), then Profiles → + → Distribution →
  Developer ID → that App ID → the Developer ID Application certificate of `MACOS_CERTIFICATE_P12`.
  The downloaded `.provisionprofile` goes, base64-encoded, into a secret of the environment
  `release` (`MACOS_PROVISIONING_PROFILE`), and the run copies it to
  `Hubloo.app/Contents/embedded.provisionprofile` before signing. The profile expires with the
  certificate and is renewed with it.

The user needs iCloud Keychain turned on (System Settings → Apple Account → iCloud → Passwords and
Keychain) for the items to reach the other Macs.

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

The public client id of the OAuth App, `HUBLOO_GITHUB_CLIENT_ID`, is a variable of the repository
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

A local dry run of every step but notarization and publishing, with a throwaway Sparkle key that
never leaves a temporary directory nor reaches a keychain:

```
tmp="$(mktemp -d)"
HOME="$tmp" scripts/release-tools.sh git-cliff sparkle          # the pinned tools, in $tmp/.local/bin
swift -e 'import CryptoKit; let k = Curve25519.Signing.PrivateKey()
print(k.rawRepresentation.base64EncodedString()); print(k.publicKey.rawRepresentation.base64EncodedString())' \
  | { read -r private; read -r public; printf %s "$private" >"$tmp/sparkle.key"; printf %s "$public" >"$tmp/sparkle.pub"; }
SPARKLE_ED_PRIVATE_KEY="$(cat "$tmp/sparkle.key")" SPARKLE_PUBLIC_ED_KEY="$(cat "$tmp/sparkle.pub")" \
  scripts/release-sparkle-key.sh
make dmg VERSION=1.2.3 SPARKLE_PUBLIC_ED_KEY="$(cat "$tmp/sparkle.pub")"
"$tmp/.local/bin/git-cliff" --unreleased --tag v1.2.3 --strip all --output dist/CHANGELOG.md
SPARKLE_ED_PRIVATE_KEY="$(cat "$tmp/sparkle.key")" SIGN_UPDATE="$tmp/.local/bin/sign_update" \
  scripts/release-appcast.sh dist/Hubloo-1.2.3.dmg 1.2.3 dist/CHANGELOG.md dist/appcast.xml
"$tmp/.local/bin/sign_update" --verify --ed-key-file "$tmp/sparkle.key" dist/appcast.xml
"$tmp/.local/bin/sign_update" --verify --ed-key-file "$tmp/sparkle.key" dist/Hubloo-1.2.3.dmg \
  "$(grep -o 'sparkle:edSignature="[^"]*"' dist/appcast.xml | cut -d '"' -f 2)"
rm -rf "$tmp"
```

The seed CryptoKit prints is the format `generate_keys -x` exports. `spctl --assess` rejects the ad
hoc app, as it should: only notarization makes Gatekeeper accept it.

## Before the first release

What only the owner can provide, in this order. Nothing else is missing: the workflow, the scripts
and the Makefile run end to end in a dry run.

1. **Apple Developer Program** membership of the organization (developer.apple.com/programs,
   99 USD a year, a D-U-N-S number for an organization), and the Account Holder at hand: only that
   role creates a Developer ID certificate.
2. **The `release` environment** of the repository, restricted to the tags `v*` (the commands of
   [Secrets](#secrets)).
3. **The Developer ID certificate**: `MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD`,
   `MACOS_KEYCHAIN_PASSWORD`, `APPLE_TEAM_ID`. A "Developer ID Application" certificate, not
   "Apple Development" nor "Developer ID Installer".
4. **The App Store Connect API key**: `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`,
   `APP_STORE_CONNECT_KEY_P8`. A team key (not an individual key), created by an Admin.
5. **The Sparkle keys**: `SPARKLE_ED_PRIVATE_KEY` (secret) and `SPARKLE_PUBLIC_ED_KEY` (variable).
   `generate_keys` is not installed by `scripts/release-tools.sh`: take it from
   `Sparkle-2.10.1.tar.xz` of github.com/sparkle-project/Sparkle/releases, whose SHA-256 is the
   `SPARKLE_SHA256` of that script (`shasum -a 256`), at `./bin/generate_keys`. Back the private key
   up in a password manager before anything else: an app built with the public key accepts updates
   signed by that private key only, forever.
6. **Checks**: `gh secret list --env release` lists the eight secrets, `gh variable list --env release`
   the variable, and `gh secret list` and `gh variable list` (the repository level) none of them.
7. **A first tag**, `v0.1.0` for instance (see the top of this page). If the run fails before
   `publish`, delete the tag (`git push origin :refs/tags/vX.Y.Z`), fix, and tag again: nothing was
   published.
