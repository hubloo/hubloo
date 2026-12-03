# Release

Hubloo publishes no release: whoever wants the app builds it, signed with their own Apple
certificate, and distributes it themselves, for instance to their team through their own bucket of
updates (Internal distribution). Apple Silicon only.

Everything that names a signer stays out of the repository: the team, the certificates, the
provisioning profiles, the notarization profile, the public Sparkle key and the bucket of updates
go in `apps/mac/Local.xcconfig`, which git ignores and `apps/mac/Hubloo.xcconfig` includes; the
secrets stay in the login keychain.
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
| `HUBLOO_R2_BUCKET`                               | the name of the R2 bucket `make publish` uploads to (Internal distribution)                              |
| `HUBLOO_R2_ENDPOINT`                             | the endpoint of the S3 API of that bucket, `https:/$()/<account id>.r2.cloudflarestorage.com`            |
| `HUBLOO_UPDATES_URL`                             | the public URL of that bucket, whose `appcast.xml` is `SPARKLE_FEED_URL`                                 |

A key without `[config=…]` applies to both configurations. Every key is optional. Without the signing keys the app is signed ad hoc, and without
`DEVELOPMENT_TEAM` it holds no keychain group; without `HUBLOO_NOTARY_PROFILE` nothing is notarized; without both Sparkle keys the
app never checks for updates and shows no menu item for it. The settings are read from
`Hubloo.xcconfig` only: `project.yml` sets none of them, since a setting of the project would win
over the file. `make` passes `HUBLOO_GITHUB_CLIENT_ID`, `SPARKLE_PUBLIC_ED_KEY`, `SPARKLE_FEED_URL`,
`SIGN_IDENTITY` and `NOTARY_PROFILE` given on its command line over the file; `NOTARY_PROFILE=-`
notarizes nothing. `make release-app` also compiles `DEVELOPMENT_TEAM`, `SPARKLE_PUBLIC_ED_KEY` and
the feed next to `SPARKLE_FEED_URL` into the service it embeds, for `hubloo update` (The service
alone). `make publish` reads the three keys of the bucket, the Sparkle keys and the
notarization profile from the environment first, then from the file.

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
`kSecAttrSynchronizable`), and the key of its cache in the same keychain, on this device only. The
key the person signs with on the remote machines (docs/remote.md) is synced the same way, under a
service of its own, `com.hubloo.keys`, so that removing the `com.hubloo.secrets` items below never
removes it: a lost key is paired again with `hubloo pair --user` on every machine. Each key is an
item of its own, named after its key id (`person-key.<key id>`), and two items name the key of the
person and, during a change of key, the previous one (`current-person-key`,
`previous-person-key`): two devices that each make a key before the keychain synced end up holding
both, and the app tries every key it holds on a machine that refuses one, so every machine paired
with either stays reachable; the next change of key moves them all to one key. The app makes no key
while no keychain takes writes, since a pairing would use up its code for a key gone at the next
launch. That keychain serves only an app holding a keychain entitlement:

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
  (`ServiceSetup`). On a Mac without the app, `hubloo update` updates it from the feed of the
  archives of the service (The service alone).

To serve your own updates: create the keys with `generate_keys` of Sparkle 2.10.1 (the release
pinned in `scripts/release-tools.sh` and the app), put the public key in `SPARKLE_PUBLIC_ED_KEY`,
and keep the private key in a password manager: an app built with the public key accepts updates
signed by that private key only, forever. For each version, `scripts/release-appcast.sh` writes the
signed feed of the disk image (`SPARKLE_DOWNLOAD_URL` the folder you serve it from), which you
publish at `SPARKLE_FEED_URL`. It signs with `SPARKLE_ED_PRIVATE_KEY`, else with the key
`generate_keys` left in the login keychain when `SPARKLE_KEY_ACCOUNT` names its account (`ed25519`).
`make publish` does all of it for an R2 bucket (Internal distribution).

## Internal distribution

`make publish` serves your build to your team: it builds a release, checks it, and uploads it to a
Cloudflare R2 bucket from which the apps installed update themselves through Sparkle.

### The policy

Hubloo publishes no release, on GitHub or anywhere else, and no workflow of the repository signs or
publishes anything. Whoever distributes the app runs their own bucket, with their own Developer ID
certificate and their own Sparkle keys, from their own Mac. Nothing that names them enters the
repository: their settings go in `apps/mac/Local.xcconfig`, their secrets in their login keychain.

### Once: the bucket

1. **The bucket**: Cloudflare dashboard → R2 Object Storage → Create bucket. Any name; it is
   `HUBLOO_R2_BUCKET`.
2. **Public access**, in the settings of the bucket: either its Public Development URL (r2.dev),
   turned on, which serves `https://pub-<id>.r2.dev`, rate limited and never cached, enough for a
   team; or a Custom Domain, a domain of your Cloudflare account, which Cloudflare caches as the
   uploads say. That URL, without a trailing slash, is `HUBLOO_UPDATES_URL`. The bucket is served
   from its root: a path after the domain is the folder of the objects in the bucket.
3. **An API token**: R2 Object Storage → Manage API tokens → Create API token, with the permission
   **Object Read & Write**, applied to **that bucket only**. Cloudflare shows its Access Key ID and
   its Secret Access Key once, and the S3 endpoint of your account,
   `https://<account id>.r2.cloudflarestorage.com`, which is `HUBLOO_R2_ENDPOINT` (an EU bucket has
   its own, `https://<account id>.eu.r2.cloudflarestorage.com`).
4. **The credentials**, in your login keychain, each typed at the prompt, so never in the history of
   the shell:

   ```
   security add-generic-password -U -s hubloo-r2 -a access-key-id -w
   security add-generic-password -U -s hubloo-r2 -a secret-access-key -w
   ```

   `make publish` reads them back with `security find-generic-password -s hubloo-r2 -a <account> -w`.
   `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY` in its environment win over them, and
   `R2_KEYCHAIN_SERVICE` names another service. Never put them in an xcconfig, whose settings reach
   the logs of the build, nor on a command line, which any process of the Mac reads (`ps`).

5. **The tools**: `scripts/release-tools.sh git-cliff sparkle` installs the pinned git-cliff,
   `sign_update` and `generate_keys` into `~/.local/bin`.
6. **The Sparkle keys**, once and for good: `~/.local/bin/generate_keys` creates the key pair, keeps
   the private key in your login keychain (account `ed25519`) and prints the public key, which is
   `SPARKLE_PUBLIC_ED_KEY`; `generate_keys -p` prints it again. Back the private key up at once:
   `generate_keys -x <file>` exports it, which goes in your password manager before the file is
   deleted; `generate_keys -f <file>` imports it on another Mac. Every app you ship trusts that key
   alone, forever: lose it and the installed apps never update again, and each colleague must
   install by hand a build with a new key; leak it and whoever also reaches your bucket can push them
   any code.
7. **`apps/mac/Local.xcconfig`**: the keys of Build it yourself, for the Developer ID and the
   notarization, then:

   ```
   HUBLOO_R2_BUCKET = your-bucket
   HUBLOO_R2_ENDPOINT = https:/$()/your-account-id.r2.cloudflarestorage.com
   HUBLOO_UPDATES_URL = https:/$()/pub-your-bucket-id.r2.dev
   SPARKLE_FEED_URL = https:/$()/pub-your-bucket-id.r2.dev/appcast.xml
   SPARKLE_PUBLIC_ED_KEY = the public key of generate_keys
   ```

| Secret                    | Kept in                                                                                                          |
| ------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| R2 Access Key ID          | the login keychain, service `hubloo-r2`, account `access-key-id`; or `R2_ACCESS_KEY_ID`                          |
| R2 Secret Access Key      | the login keychain, service `hubloo-r2`, account `secret-access-key`; or `R2_SECRET_ACCESS_KEY`                  |
| the private Sparkle key   | the login keychain, where `generate_keys` put it (`SPARKLE_KEY_ACCOUNT`, `ed25519`); or `SPARKLE_ED_PRIVATE_KEY` |
| the notarization password | the login keychain, in the profile of notarytool `HUBLOO_NOTARY_PROFILE`                                         |

### Each release: one command

On a clean checkout of the commit to ship:

```
make publish VERSION=1.4.0
```

`scripts/release-publish.sh` then, in this order:

1. **Refuses**, before building anything, when the version is not `X.Y.Z`, when the tree holds a
   change, tracked or not, when a setting is missing, when `SPARKLE_FEED_URL` is not
   `HUBLOO_UPDATES_URL/appcast.xml`, when the bucket refuses the credentials, when the version is not
   greater than the one of the live feed, read at its public URL, when its disk image is in the bucket
   already, or when the private Sparkle key does not sign what `SPARKLE_PUBLIC_ED_KEY` verifies.
2. **Builds** `make dmg`, signed with the Developer ID, notarized and stapled, and the archive of
   the service, notarized (The service alone), without the secrets in the environment of the
   build.
3. **Refuses** a disk image whose app is not that version, does not read its updates from
   `SPARKLE_FEED_URL`, holds another `SUPublicEDKey`, or whose app or disk image is not signed with a
   Developer ID, not stapled (`stapler validate`) or rejected by Gatekeeper (`spctl --assess`). It
   checks the app of the mounted disk image, as a colleague installs it. It refuses an archive of the
   service that holds anything but `hubloo` and `hubloo-runner`, binaries other than those the app
   embeds, binaries not signed with a Developer ID, a service that does not require the team that
   signs it of the code of an update (searched for in its code, its signature removed), or that does
   not read `HUBLOO_UPDATES_URL/service-appcast.xml` with `SPARKLE_PUBLIC_ED_KEY`.
4. **Writes** `dist/CHANGELOG.md`, the commits since the last tag `vX.Y.Z` (git-cliff), and the feeds
   `dist/appcast.xml` of the disk image and `dist/service-appcast.xml` of the archive
   (`scripts/release-appcast.sh`, `SPARKLE_DOWNLOAD_URL` the public URL), and checks that the public
   key of the app verifies the signatures of the feeds, the disk image and the archive.
5. **Uploads**, in this order, so that a feed never names a file the bucket lacks, and the feed of
   the app, whose version the next publication compares with, comes last:

   | Object                      | `Cache-Control`                       |
   | --------------------------- | ------------------------------------- |
   | `Hubloo-X.Y.Z.dmg`          | `public, max-age=31536000, immutable` |
   | `hubloo-service-X.Y.Z.zip`  | `public, max-age=31536000, immutable` |
   | `Hubloo-latest.dmg`         | `no-cache`                            |
   | `hubloo-service-latest.zip` | `no-cache`                            |
   | `service-appcast.xml`       | `no-cache`                            |
   | `appcast.xml`               | `no-cache`                            |

   The disk images and archives of the earlier versions stay. It then reads the live feeds back.

6. **Tags** the commit `vX.Y.Z`, in your clone only: the notes of the next release start there. The
   notes of the first release hold every commit, which no app shows, since none updates to it.

The first time `sign_update` reads the private key, macOS asks whether to allow it: Always Allow.
The check of the keys runs before the build, so the question comes before the long wait.

`make publish VERSION=1.4.0 DRY_RUN=1` (or `DRY_RUN=true`; `0` or nothing publishes, any other value
stops) does everything but the uploads and the tag, and prints the uploads and their URLs, never a
secret; without credentials, it skips the check of the bucket. Then
`make publish VERSION=1.4.0 PUBLISH_FLAGS=--no-build` publishes the very disk image and archive the
dry run built and checked, checked again. `--no-build` also finishes a publication cut off halfway:
it uploads the versioned disk image and archive again only if the bucket lacks them, and refuses
one that differs.

The uploads go through the S3 API of R2 with the first curl on the `PATH`, the one of macOS unless
another comes before it, which signs the requests itself (`--aws-sigv4`, curl 7.75 or later):
nothing to install, nothing to pin, and the credentials reach it on its standard input, never on a
command line. No other tool sees a secret in its environment: the private Sparkle key goes to the
two calls that sign only.

### A colleague's first install

Send them `HUBLOO_UPDATES_URL/Hubloo-latest.dmg`, for instance
`https://pub-<id>.r2.dev/Hubloo-latest.dmg`. They open it, drag Hubloo onto Applications and open
it: notarized and stapled, it opens without a warning of Gatekeeper. The app then checks the feed
once a day, and when asked (Check for Updates…), and installs each release you publish.

### Rolling back

Sparkle offers only a version greater than the one installed: a release is never withdrawn, it is
replaced. Publish a higher version that fixes or reverts the faulty commits, or one built from the
commit of the last good release, `git switch --detach v1.3.2` then `make publish VERSION=1.4.1`.
Never delete or replace a disk image the feed names: it is cached as immutable.

## The service alone

A Mac without a screen, where nobody runs the app, runs the service alone (docs/remote.md): the
release makes, beside the disk image, the archive `dist/hubloo-service-X.Y.Z.zip`, and
`make publish` serves it with its own feed.

### The archive

`make dmg` ends with `make release-service`: `scripts/release-service.sh` puts the `hubloo` and the
`hubloo-runner` of `dist/Hubloo.app`, the very binaries the app embeds, signed with the Developer ID
and the hardened runtime by `scripts/release-sign.sh`, into a zip archive that holds nothing else,
and refuses binaries whose signature is broken, that are not `com.hubloo.service` and
`com.hubloo.runner`, not built for arm64, or a runner without `allow-jit`. The archive is then
notarized as the app is (`scripts/release-notarize-local.sh`): a zip archive takes no ticket, and
Gatekeeper asks Apple for the one of its binaries.

`make release-app` compiles into the service the settings of `hubloo update`
(`scripts/release-service-settings.sh`), each from the environment or the command line of make,
else from `apps/mac/Local.xcconfig`:

| Linked into `internal/update` | From                                                                      |
| ----------------------------- | ------------------------------------------------------------------------- |
| `FeedURL`                     | `SERVICE_FEED_URL`, else `service-appcast.xml` next to `SPARKLE_FEED_URL` |
| `PublicKey`                   | `SPARKLE_PUBLIC_ED_KEY`: the archives are signed with the key of the app  |
| `TeamID`                      | `DEVELOPMENT_TEAM`: the team whose Developer ID signs the binaries        |

A service built without the feed or the key never updates itself, as an app without the Sparkle
keys; one built without the team refuses to install an update, whose code it cannot check.

### The feed

`service-appcast.xml`, next to `appcast.xml` in the bucket, is a Sparkle feed of one item, the
archive, written and signed as the feed of the app (`scripts/release-appcast.sh`). `hubloo update`
runs as the installed `hubloo`, `~/.local/opt/hubloo/hubloo`, and refuses to run as another, since it
compares the feed with its own version; `hubloo update --check`, which changes nothing, runs from
anywhere. It first checks that `hubloo install` installed the service
and that the app did not register the label, then reads the feed only once its EdDSA signature
matches the key compiled in, takes the newest version greater than its own, downloads the archive,
checks its EdDSA signature and length, refuses one that holds anything but the two binaries, then
checks the code signature of each binary (`codesign --verify --strict` against the requirement of a
Developer ID Application certificate of the team, under the identifier of the binary).

It then keeps the installed binaries aside as `hubloo.previous` and `hubloo-runner.previous`, links
to the same files, replaces each binary as a new file, and restarts the service with its job kept
loaded: `launchctl kill SIGTERM`, which gives the service the time to stop its sessions, and
`KeepAlive` starts it again, on the new binaries. Once the service logs `listening` again, after the
line `starting` of its new process, the binaries kept aside are removed. When a binary cannot be
replaced, or the new service does not listen within a minute, they are put back, and the service,
if it was restarted, restarts again on them. A Ctrl-C while the command waits for the service to
listen does the same: the command puts back the binaries kept aside and restarts the service on
them before it ends, so that the service never runs a runner of another version than its own. A
command killed instead, by a lost SSH connection or as one run from a session of that service,
which its stop ends, puts nothing back: launchd starts the service again, on the new binaries. An installed service that does not
run is started, whether there is an update or not. `--check` only says whether there is one, and
whether the service runs; `--feed` reads another feed, still checked with the key compiled in.

### Installing a Mac without a screen

Claude Code is a prerequisite of the machine. Over SSH, on the account the service runs as, logged
in to the graphical session the Mac keeps open:

```
curl -fLO https://pub-<id>.r2.dev/hubloo-service-latest.zip
mkdir hubloo-service && ditto -x -k hubloo-service-latest.zip hubloo-service
hubloo-service/hubloo install --network mtls --public-url https://100.96.140.41:7443
~/.local/opt/hubloo/hubloo doctor
```

`hubloo install` copies the `hubloo` it runs and the `hubloo-runner` next to it into
`~/.local/opt/hubloo`, each as a new file, writes the LaunchAgent
`~/Library/LaunchAgents/com.hubloo.service.plist` (`RunAtLoad`, `KeepAlive`, the network in
`HUBLOO_NETWORK`, `HUBLOO_NETWORK_ADDRESS` and `HUBLOO_PUBLIC_URL`, the logs appended to
`~/Library/Logs/Hubloo/hubloo.log`, absolute paths since launchd expands no `~`), loads it into
`gui/<uid>` and waits for the line `listening` the service then logs, on its socket and on the
network port. It refuses to run where the app registered `com.hubloo.service`, the label of its own
service: launchd holds one job per label. `--force` replaces the service of the app, until the app
registers it again. Run `hubloo install` again to change the network.

`hubloo uninstall` boots the job out, removes the LaunchAgent and the binaries, those an update cut
off left aside too, keeps the data directory and the logs, and leaves alone a service the app
registered. `hubloo update` updates the
binaries in place; the sessions resume as after any restart. `hubloo doctor` also reports the
network of the job, whether its port listens, the certificate of `mtls` and whether `cloudflared`
runs behind Cloudflare.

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
No tag triggers it, and nothing is published. No workflow signs or publishes anything: a release is
published from the Mac of whoever distributes it, with their keys (Internal distribution).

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
make dmg VERSION=1.2.3 SPARKLE_PUBLIC_ED_KEY="$(cat "$tmp/sparkle.pub")" SPARKLE_FEED_URL=https://example.com/appcast.xml
"$tmp/.local/bin/git-cliff" --unreleased --tag v1.2.3 --strip all --output dist/CHANGELOG.md
SPARKLE_ED_PRIVATE_KEY="$(cat "$tmp/sparkle.key")" SIGN_UPDATE="$tmp/.local/bin/sign_update" \
  scripts/release-appcast.sh dist/Hubloo-1.2.3.dmg 1.2.3 dist/CHANGELOG.md dist/appcast.xml
"$tmp/.local/bin/sign_update" --verify --ed-key-file "$tmp/sparkle.key" dist/appcast.xml
"$tmp/.local/bin/sign_update" --verify --ed-key-file "$tmp/sparkle.key" dist/Hubloo-1.2.3.dmg \
  "$(grep -o 'sparkle:edSignature="[^"]*"' dist/appcast.xml | cut -d '"' -f 2)"
SPARKLE_ED_PRIVATE_KEY="$(cat "$tmp/sparkle.key")" SIGN_UPDATE="$tmp/.local/bin/sign_update" \
  GIT_CLIFF="$tmp/.local/bin/git-cliff" SPARKLE_PUBLIC_ED_KEY="$(cat "$tmp/sparkle.pub")" \
  HUBLOO_R2_BUCKET=example HUBLOO_R2_ENDPOINT=https://example.r2.cloudflarestorage.com \
  HUBLOO_UPDATES_URL=https://example.com SPARKLE_FEED_URL=https://example.com/appcast.xml \
  scripts/release-publish.sh --dry-run --ad-hoc --no-build 1.2.3
rm -rf "$tmp"
```

`make dmg` also packages `dist/hubloo-service-1.2.3.zip`, whose service reads
`https://example.com/service-appcast.xml` with the throwaway key; the publication writes and checks
`dist/service-appcast.xml` as it does `dist/appcast.xml`.

The seed CryptoKit prints is the format `generate_keys -x` exports. The last command runs the whole
publication on that disk image but the uploads: example.com answers 404 as an empty bucket does,
and `--ad-hoc`, which goes with `--dry-run` only, skips the checks of the Developer ID and of the
notarization and reads no credentials of the bucket, so it never reaches one. With
`SPARKLE_ED_PRIVATE_KEY` set, as here, it reads no keychain either; without it, `sign_update` reads
the private key from the login keychain.
`make test-scripts` runs the publication against fakes of the tools it drives, the bucket, the
keychain and the signatures among them.
