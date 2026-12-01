# Release

Hubloo publishes no release: whoever wants the app builds it, signed with their own Apple
certificate, and distributes it themselves. Apple Silicon only.

Everything that names a signer stays out of the repository: the team, the certificates, the
provisioning profiles, the notarization credentials and the Sparkle keys go in
`apps/mac/Local.xcconfig`, which git ignores and `apps/mac/Hubloo.xcconfig` includes.
`apps/mac/Local.xcconfig.example` lists every key with placeholders. A build without that file, as
CI makes, is signed ad hoc.

## Local configuration

| Key                                              | What                                                                                                     |
| ------------------------------------------------ | -------------------------------------------------------------------------------------------------------- |
| `HUBLOO_GITHUB_CLIENT_ID`                        | the public client id of the OAuth App the app logs in to (docs/connectors.md)                            |
| `DEVELOPMENT_TEAM`                               | the team that signs the app (10 characters); it turns on the keychain group of the app                   |
| `CODE_SIGN_STYLE[config=Debug]`                  | `Automatic`, Xcode manages the development profile of `make mac`; or `Manual` with a profile             |
| `CODE_SIGN_IDENTITY[config=Debug]`               | `Apple Development`, or the full name of that certificate                                                |
| `PROVISIONING_PROFILE_SPECIFIER[config=Debug]`   | with `Manual`, a macOS App Development profile of the App ID `com.hubloo.app`                            |
| `CODE_SIGN_STYLE[config=Release]`                | `Manual`                                                                                                 |
| `CODE_SIGN_IDENTITY[config=Release]`             | `Developer ID Application`                                                                               |
| `PROVISIONING_PROFILE_SPECIFIER[config=Release]` | the name or the UUID of a Developer ID provisioning profile of the App ID `com.hubloo.app`               |
| `HUBLOO_NOTARY_PROFILE`                          | the keychain profile of notarytool `make release-app` and `make dmg` notarize with, without `[config=…]` |
| `SPARKLE_FEED_URL`                               | the feed of the updates, written `https:/$()/host/appcast.xml` (`//` starts a comment in an xcconfig)    |
| `SPARKLE_PUBLIC_ED_KEY`                          | the public EdDSA key the updates and the feed are signed with                                            |

A key without `[config=…]` applies to both configurations. Every key is optional. Without the signing keys the app is signed ad hoc, and without
`DEVELOPMENT_TEAM` it holds no keychain group; without `HUBLOO_NOTARY_PROFILE` nothing is notarized; without both Sparkle keys the
app never checks for updates and shows no menu item for it. The settings are read from
`Hubloo.xcconfig` only: `project.yml` sets none of them, since a setting of the project would win
over the file. `make` passes `HUBLOO_GITHUB_CLIENT_ID`, `SPARKLE_PUBLIC_ED_KEY`, `SPARKLE_FEED_URL`,
`SIGN_IDENTITY` and `NOTARY_PROFILE` given on its command line over the file; `NOTARY_PROFILE=-`
notarizes nothing.

## Build it yourself

1. **An Apple Developer Program membership** (developer.apple.com/programs). Only its Account
   Holder creates a Developer ID certificate.
2. **The certificates**, in your login keychain: "Apple Development" for `make mac` and "Developer
   ID Application" for the release (Xcode → Settings → Accounts → Manage Certificates → +).
3. **The App ID** `com.hubloo.app` of your team (developer.apple.com → Identifiers), then a
   **Developer ID provisioning profile** of it (Profiles → + → Developer ID). Install it by a
   double click, or Xcode → Settings → Accounts → Download Manual Profiles. The keychain group is a
   restricted entitlement: macOS launches an app that holds it only with a profile that grants it,
   which every profile of the team does (`<team>.*`).
4. **Notarization**, once: `xcrun notarytool store-credentials <profile> --apple-id <your Apple ID>
   --team-id <team>`, with an app-specific password of appleid.apple.com, or `--key`, `--key-id`
   and `--issuer` for an App Store Connect API key. The credentials stay in your keychain.
5. **`apps/mac/Local.xcconfig`**: `cp apps/mac/Local.xcconfig.example apps/mac/Local.xcconfig`,
   then uncomment and fill in the keys.
6. **The development build**: `make mac XCODEBUILD_FLAGS=-allowProvisioningUpdates` the first
   time, so that Xcode registers the Mac and creates the development profile; `make mac` after.
7. **The release**: `make dmg VERSION=X.Y.Z` builds `dist/Hubloo.app`, signs it with the Developer
   ID and the hardened runtime, notarizes and staples it, then packages, signs, notarizes and
   staples `dist/Hubloo-X.Y.Z.dmg`. Distribute that disk image as you like.

`make release-app` stops at the app. `SIGN_IDENTITY` names another identity of the keychain, `-`
signs ad hoc; unset, the release is signed again with the identity Xcode signed it with.

## Keychain

The app keeps the API key, the GitHub token and the environment of the sessions in the iCloud
Keychain, which is the data protection keychain (`kSecUseDataProtectionKeychain`,
`kSecAttrSynchronizable`), and the key of its cache in the same keychain, on this device only.
That keychain serves only an app holding a keychain entitlement:

- **Signed by a team**: the app holds `apps/mac/Hubloo.entitlements`, resolved by Xcode:
  `com.apple.application-identifier = <team>.com.hubloo.app`,
  `com.apple.developer.team-identifier = <team>` and `keychain-access-groups = [<team>.com.hubloo]`,
  and writes its items in that group. The build writes the team
  in the Info.plist (`HublooTeamIdentifier`), from which Kit names the group
  (`KeychainAccessGroup`). An app or a helper of the same team that should share the secrets takes
  the same entitlement.
- **Ad hoc**: the app holds no entitlement (`apps/mac/AdHoc.entitlements`). Its reads of the data
  protection keychain only find nothing (`errSecItemNotFound`); its writes fail with
  `errSecMissingEntitlement`. At launch the app probes a write, deleting an item that never exists
  (`chooseSecretStore`), and on that status keeps the secrets in the login keychain of the Mac
  instead, unsynced, without the group, which that keychain does not know. Only when the login
  keychain refuses writes too do the secrets last one launch, in memory. Any other status, as
  `errSecInteractionNotAllowed` before the first unlock, keeps the iCloud Keychain. Each fallback is
  logged (subsystem `com.hubloo.kit`, category `secrets`), never with a secret. A secret kept in the
  login keychain is not moved to the iCloud Keychain once the app is signed by a team: it is entered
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
A build signed with a team keeps a stable signature and keeps its secrets.

`Hubloo.xcconfig` chooses the file from `DEVELOPMENT_TEAM`. The service and the runner hold no
keychain entitlement: they receive the secrets with each session.

The user needs iCloud Keychain turned on (System Settings → Apple Account → iCloud → Passwords and
Keychain) for the items to reach the other Macs.

## Updates

- With a feed and a key (`SPARKLE_FEED_URL`, `SPARKLE_PUBLIC_ED_KEY`), the app checks the feed once
  a day, and from the menus ("Rechercher les mises à jour…"). Without them it never checks.
- Sparkle reads the feed only when its EdDSA signature matches `SUPublicEDKey`
  (`SURequireSignedFeed`), and installs an update only when the signature of the disk image matches
  too.
- Sparkle checks that signature before it unpacks the disk image (`SUVerifyUpdateBeforeExtraction`),
  so an archive nobody signed is never opened.
- The service is updated with the app: the new app embeds the new `hubloo` and `hubloo-runner`, and
  at its next launch registers the service again, since the build it embeds changed
  (`ServiceSetup`).

To serve your own updates: create the keys with `generate_keys` of Sparkle 2.10.1 (the release
pinned in `scripts/release-tools.sh` and the app), put the public key in `SPARKLE_PUBLIC_ED_KEY`,
and keep the private key in a password manager: an app built with the public key accepts updates
signed by that private key only, forever. For each version, `scripts/release-appcast.sh` writes the
signed feed of the disk image (`SPARKLE_DOWNLOAD_URL` the folder you serve it from), which you
publish at `SPARKLE_FEED_URL`. It signs with `SPARKLE_ED_PRIVATE_KEY`, else with the key
`generate_keys` left in the login keychain when `SPARKLE_KEY_ACCOUNT` names its account (`ed25519`).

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

| Code                    | Identifier           | Entitlements                                               |
| ----------------------- | -------------------- | ---------------------------------------------------------- |
| `Hubloo.app`            | `com.hubloo.app`     | `keychain-access-groups` once a team signs it, none ad hoc |
| `Helpers/hubloo`        | `com.hubloo.service` | none                                                       |
| `Helpers/hubloo-runner` | `com.hubloo.runner`  | `allow-jit` (`apps/mac/Runner.entitlements`)               |
| Sparkle and its helpers | their own            | none, as Sparkle ships them                                |

The runner is a Bun executable: under the hardened runtime without `allow-jit`, JavaScriptCore
falls back to its interpreter, tens of times slower. It needs no other exception: it loads no native
module and spawns Claude Code as a separate executable. `scripts/release-sign.sh` signs everything
from the inside out, gives the app back the entitlements Xcode resolved for it but
`get-task-allow`, and refuses a build that is not arm64, lacks `allow-jit` on the runner, allows
debugging anywhere, or holds a keychain group without a provisioning profile.

## The workflow

`.github/workflows/release.yml` is a manual dry run of the release (Actions → release → Run
workflow): it needs no secret, signs ad hoc, and keeps the disk image as the artifact of the run.
No tag triggers it, and nothing is published.

## Dry runs

`make dmg` without `apps/mac/Local.xcconfig` builds and signs ad hoc `dist/Hubloo.app` and
`dist/Hubloo-0.0.0.dmg`. `spctl --assess` rejects the ad hoc app, as it should: only notarization
makes Gatekeeper accept it.

To check what a configuration resolves to without signing anything:

```
xcodebuild -project apps/mac/Hubloo.xcodeproj -scheme Hubloo -configuration Release -showBuildSettings \
  | grep -E ' (DEVELOPMENT_TEAM|CODE_SIGN_STYLE|CODE_SIGN_IDENTITY|CODE_SIGN_ENTITLEMENTS|PROVISIONING_PROFILE_SPECIFIER|SPARKLE_FEED_URL|SPARKLE_PUBLIC_ED_KEY) ='
```

A local dry run of the update feed, with a throwaway Sparkle key that never leaves a temporary
directory nor reaches a keychain:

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

The seed CryptoKit prints is the format `generate_keys -x` exports.
