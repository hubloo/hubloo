#!/usr/bin/env bash
# Publishes a release to your bucket of updates, a Cloudflare R2 bucket served at a public URL,
# from which the installed apps update themselves, and hubloo update the services of the Macs
# without a screen: builds the disk image signed with your Developer ID, notarized and stapled, and
# the archive of the service alone, notarized (make dmg), writes the changelog and the two signed
# Sparkle feeds, checks them, then uploads the disk image and the archive, their copies under names
# that never change for first installs, and the feeds last, so that a feed never names a file the
# bucket lacks. docs/release.md (Internal distribution) sets it up.
#
#   scripts/release-publish.sh [--dry-run] [--no-build] [--ad-hoc] X.Y.Z
#
# --dry-run does everything but the uploads, and prints them. --no-build publishes the disk image
# and the archive an earlier run built, dist/Hubloo-X.Y.Z.dmg and dist/hubloo-service-X.Y.Z.zip,
# checked again. --ad-hoc, with --dry-run only, builds
# the app signed ad hoc and not notarized, skips the checks of its signature, and reads no
# credentials of the bucket.
#
# The settings come from the environment, else from the Release build settings, which Xcode reads
# from apps/mac/Local.xcconfig: HUBLOO_R2_BUCKET, HUBLOO_R2_ENDPOINT, HUBLOO_UPDATES_URL,
# SPARKLE_FEED_URL, SPARKLE_PUBLIC_ED_KEY and the notarization profile (NOTARY_PROFILE, else
# HUBLOO_NOTARY_PROFILE). The credentials of the bucket come from the environment,
# R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY, else from the login keychain: the passwords of the
# service R2_KEYCHAIN_SERVICE (hubloo-r2) for the accounts access-key-id and secret-access-key. The
# private Sparkle key is SPARKLE_ED_PRIVATE_KEY, else the item generate_keys wrote in the login
# keychain, for the account SPARKLE_KEY_ACCOUNT (ed25519). No secret is ever printed, written to
# disk or passed on a command line, and none stays in the environment: the private Sparkle key
# reaches the two calls that sign only, the credentials curl only, on its standard input.
set -euo pipefail

usage() {
  echo "usage: scripts/release-publish.sh [--dry-run] [--no-build] [--ad-hoc] X.Y.Z" >&2
  exit 2
}

fail() {
  echo "error: $*" >&2
  exit 1
}

dry_run=false
build=true
ad_hoc=false
version=""
for argument in "$@"; do
  case "$argument" in
    --dry-run) dry_run=true ;;
    --no-build) build=false ;;
    --ad-hoc) ad_hoc=true ;;
    -*) usage ;;
    *)
      [[ -z "$version" ]] || usage
      version="$argument"
      ;;
  esac
done

# Make builds 0.0.0 for any other version (APP_VERSION), and Sparkle compares the three numbers.
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "the version must be X.Y.Z, not '$version'"
if $ad_hoc && ! $dry_run; then
  fail "--ad-hoc goes with --dry-run only: an ad hoc build is never published"
fi

# The secrets of the environment move to variables of this shell, out of the environment of every
# tool: xcodebuild hands its environment to the scripts of the build, whose logs it keeps.
sparkle_private_key="${SPARKLE_ED_PRIVATE_KEY:-}"
access_key_id="${R2_ACCESS_KEY_ID:-}"
secret_access_key="${R2_SECRET_ACCESS_KEY:-}"
unset SPARKLE_ED_PRIVATE_KEY R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
dmg="dist/Hubloo-$version.dmg"
archive="dist/hubloo-service-$version.zip"
tag="v$version"
work="$(mktemp -d)"
mounted=""
cleanup() {
  if [[ -n "$mounted" ]]; then
    hdiutil detach -quiet "$mounted" || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

# without_make_flags command…: runs the command without the variables of the command line of a make
# above, which MAKEFLAGS holds and would hand to the build; that make exported them already.
without_make_flags() {
  env -u MAKEFLAGS -u MFLAGS "$@"
}

# tool name argument: the path of a release tool, from the PATH, else from ~/.local/bin where
# scripts/release-tools.sh installs it.
tool() {
  if command -v "$1" 2>/dev/null; then
    return
  fi
  [[ -x "$HOME/.local/bin/$1" ]] || fail "$1 is missing: scripts/release-tools.sh $2"
  echo "$HOME/.local/bin/$1"
}
SIGN_UPDATE="${SIGN_UPDATE:-$(tool sign_update sparkle)}"
GIT_CLIFF="${GIT_CLIFF:-$(tool git-cliff git-cliff)}"
export SIGN_UPDATE

# The release is the commit, nothing else: the build compiles every file of the tree, tracked or
# not.
if [[ -n "$(git status --porcelain)" ]]; then
  git status --short >&2
  fail "the working tree has changes: commit or remove them first"
fi
if tagged="$(git rev-parse -q --verify "refs/tags/$tag^{commit}")" && [[ "$tagged" != "$(git rev-parse HEAD)" ]]; then
  fail "the tag $tag names another commit than HEAD"
fi
echo "commit $(git rev-parse --short HEAD), clean"

# The settings missing from the environment, from the Release build settings, read once.
settings=""
names=(HUBLOO_R2_BUCKET HUBLOO_R2_ENDPOINT HUBLOO_UPDATES_URL SPARKLE_FEED_URL SPARKLE_PUBLIC_ED_KEY)
if ! $ad_hoc && [[ -z "${NOTARY_PROFILE:-}" ]]; then
  names+=(HUBLOO_NOTARY_PROFILE)
fi
for name in "${names[@]}"; do
  if [[ -n "${!name:-}" ]]; then
    continue
  fi
  if [[ -z "$settings" ]]; then
    [[ -d apps/mac/Hubloo.xcodeproj ]] || without_make_flags "${MAKE:-make}" --no-print-directory mac-project >/dev/null
    settings="$(without_make_flags xcodebuild -project apps/mac/Hubloo.xcodeproj -scheme Hubloo -configuration Release \
      -showBuildSettings 2>/dev/null)" || fail "xcodebuild cannot read the build settings"
  fi
  printf -v "$name" '%s' "$(sed -n "s/^ *$name = //p" <<<"$settings" | head -n 1)"
done
for name in HUBLOO_R2_BUCKET HUBLOO_R2_ENDPOINT HUBLOO_UPDATES_URL SPARKLE_FEED_URL SPARKLE_PUBLIC_ED_KEY; do
  [[ -n "${!name:-}" ]] || fail "$name is not set, in apps/mac/Local.xcconfig nor in the environment (docs/release.md)"
done
notary_profile="${NOTARY_PROFILE:-${HUBLOO_NOTARY_PROFILE:-}}"
if ! $ad_hoc && [[ -z "$notary_profile" ]]; then
  fail "no HUBLOO_NOTARY_PROFILE in apps/mac/Local.xcconfig: the release would not be notarized"
fi

bucket="$HUBLOO_R2_BUCKET"
endpoint="${HUBLOO_R2_ENDPOINT%/}"
updates_url="${HUBLOO_UPDATES_URL%/}"
feed_url="$updates_url/appcast.xml"
# The feed hubloo update reads, next to the one of the app (scripts/release-service-settings.sh).
service_feed_url="$updates_url/service-appcast.xml"
bucket_pattern='^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$'
endpoint_pattern='^https://[A-Za-z0-9.-]+$'
updates_pattern='^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~-]+)*$'
[[ "$bucket" =~ $bucket_pattern ]] || fail "HUBLOO_R2_BUCKET is not the name of an R2 bucket: $bucket"
[[ "$endpoint" =~ $endpoint_pattern ]] ||
  fail "HUBLOO_R2_ENDPOINT is not https://<account id>.r2.cloudflarestorage.com: $endpoint"
[[ "$updates_url" =~ $updates_pattern ]] || fail "HUBLOO_UPDATES_URL is not an https URL: $updates_url"
[[ "$SPARKLE_FEED_URL" == "$feed_url" ]] ||
  fail "SPARKLE_FEED_URL is $SPARKLE_FEED_URL, not $feed_url where the feed is published"
# The public URL serves the bucket from its root: its path is the folder of the objects.
prefix=""
if [[ "${updates_url#https://}" == */* ]]; then
  prefix="${updates_url#https://*/}/"
fi

# The credentials of the bucket, from the environment, else from the login keychain. An ad hoc dry
# run, which can never be published, reads none and leaves the bucket alone.
keychain_service="${R2_KEYCHAIN_SERVICE:-hubloo-r2}"
if $ad_hoc; then
  access_key_id=""
  secret_access_key=""
else
  if [[ -z "$access_key_id" ]]; then
    access_key_id="$(security find-generic-password -s "$keychain_service" -a access-key-id -w 2>/dev/null)" || true
  fi
  if [[ -z "$secret_access_key" ]]; then
    secret_access_key="$(security find-generic-password -s "$keychain_service" -a secret-access-key -w 2>/dev/null)" ||
      true
  fi
fi
credentials=false
if [[ -n "$access_key_id" && -n "$secret_access_key" ]]; then
  credentials=true
  # They go into a configuration of curl between quotes.
  [[ "$access_key_id$secret_access_key" =~ ^[A-Za-z0-9+/=_-]+$ ]] || fail "the R2 credentials hold unexpected characters"
elif ! $dry_run; then
  fail "no R2 credentials: R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY, or the keychain items of $keychain_service (docs/release.md)"
fi

# s3 method path option…: sends a request signed with the credentials of the bucket, for the path
# after the bucket in the URL, and prints the HTTP status; the body of the answer lands in
# $work/answer. The credentials reach curl on its standard input, never on its command line.
s3() {
  local method="$1" path="$2"
  shift 2
  printf 'user = "%s:%s"\n' "$access_key_id" "$secret_access_key" |
    curl --config - --silent --show-error --retry 3 --max-time 900 --aws-sigv4 aws:amz:auto:s3 \
      --request "$method" --output "$work/answer" --write-out '%{http_code}' "$@" "$endpoint/$bucket$path"
}

# s3_error: the code and the message of the error the bucket answered, never the request.
s3_error() {
  { grep -o -e '<Code>[^<]*</Code>' -e '<Message>[^<]*</Message>' "$work/answer" 2>/dev/null || true; } |
    sed 's/<[^>]*>//g' | paste -s -d ' ' -
}

# public url output [option…]: fetches the public url into output and prints the HTTP status.
public() {
  local url="$1" output="$2"
  shift 2
  curl --silent --show-error --max-time 60 --header 'Cache-Control: no-cache' --output "$output" \
    --write-out '%{http_code}' "$@" "$url"
}

if $credentials; then
  status="$(s3 GET "?list-type=2&max-keys=1")" || fail "cannot reach $endpoint"
  case "$status" in
    200) echo "bucket $bucket, credentials accepted" ;;
    401 | 403) fail "the bucket $bucket refuses the R2 credentials (HTTP $status): $(s3_error)" ;;
    404) fail "no bucket $bucket at $endpoint" ;;
    *) fail "the bucket $bucket answers HTTP $status: $(s3_error)" ;;
  esac
elif $ad_hoc; then
  echo "bucket $bucket, not checked: --ad-hoc"
else
  echo "bucket $bucket, not checked: no R2 credentials for this dry run"
fi

# version_gt a b: whether the version a is greater than the version b, both X.Y.Z.
version_gt() {
  local IFS=.
  local -a a b
  read -r -a a <<<"$1"
  read -r -a b <<<"$2"
  local i
  for i in 0 1 2; do
    if ((10#${a[i]} > 10#${b[i]})); then
      return 0
    elif ((10#${a[i]} < 10#${b[i]})); then
      return 1
    fi
  done
  return 1
}

# The version the installed apps have, at most: the newest of the live feed.
status="$(public "$feed_url" "$work/live.xml")" || fail "cannot read the live feed $feed_url"
case "$status" in
  200)
    live="$({ grep -o '<sparkle:version>[^<]*</sparkle:version>' "$work/live.xml" || true; } | sed 's/<[^>]*>//g' |
      sort -t . -k 1,1n -k 2,2n -k 3,3n | tail -n 1)"
    [[ "$live" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "the live feed $feed_url names no version X.Y.Z"
    version_gt "$version" "$live" ||
      fail "$version is not greater than $live, the version of the live feed: Sparkle would offer it to no one"
    echo "live feed $feed_url at $live"
    ;;
  404) echo "no live feed at $feed_url yet: the first release" ;;
  *) fail "cannot read the live feed $feed_url: HTTP $status (is the public access of the bucket on?)" ;;
esac

# etag_of name: the ETag of the object name the public URL serves, nothing when the bucket lacks
# it. A versioned disk image or archive is cached as immutable: once uploaded, it never changes. An
# earlier run that stopped after uploading it is finished with --no-build, which uploads it again
# only if it differs, and then refuses.
etag_of() {
  local status
  status="$(public "$updates_url/$1" "$work/published" --head)" || fail "cannot read $updates_url/$1"
  case "$status" in
    404) ;;
    200)
      if $build; then
        fail "$1 is in the bucket already: publish a higher version, or finish an earlier run with --no-build"
      fi
      sed -n 's/^[Ee][Tt][Aa][Gg]: *//p' "$work/published" | tr -d '"\r' | sed 's:^W/::'
      ;;
    *) fail "cannot read $updates_url/$1: HTTP $status" ;;
  esac
}
published="$(etag_of "Hubloo-$version.dmg")"
archive_published="$(etag_of "hubloo-service-$version.zip")"

# sparkle_sign option… file: signs the file with the private Sparkle key, as release-appcast.sh does.
sparkle_account="${SPARKLE_KEY_ACCOUNT:-ed25519}"
unset SPARKLE_KEY_ACCOUNT
sparkle_sign() {
  if [[ -n "$sparkle_private_key" ]]; then
    printf '%s' "$sparkle_private_key" | "$SIGN_UPDATE" --ed-key-file - "$@"
  else
    "$SIGN_UPDATE" --account "$sparkle_account" "$@"
  fi
}

# ed_verify public signature file [length]: whether signature, in base64, is the EdDSA signature of
# the first length bytes of the file, the whole file without, by the key whose public key, in
# base64, is public.
ed_verify() {
  swift -e '
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard let publicKey = Data(base64Encoded: arguments[1]),
  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
  let signature = Data(base64Encoded: arguments[2]),
  var data = FileManager.default.contents(atPath: arguments[3])
else { exit(2) }
if arguments.count > 4 {
  guard let length = Int(arguments[4]), length <= data.count else { exit(2) }
  data = data.prefix(length)
}
exit(key.isValidSignature(signature, for: data) ? 0 : 1)
' "$@"
}

# Before the build: the private key signs what the public key of the app verifies.
printf 'Hubloo %s\n' "$version" >"$work/probe"
probe_signature="$(sparkle_sign -p "$work/probe")" || fail "sign_update cannot sign with the private Sparkle key"
ed_verify "$SPARKLE_PUBLIC_ED_KEY" "$probe_signature" "$work/probe" ||
  fail "the private Sparkle key does not match SPARKLE_PUBLIC_ED_KEY: the installed apps would refuse the update"
echo "Sparkle keys match"

if $build; then
  flags=(VERSION="$version" SPARKLE_PUBLIC_ED_KEY="$SPARKLE_PUBLIC_ED_KEY" SPARKLE_FEED_URL="$SPARKLE_FEED_URL")
  if $ad_hoc; then
    flags+=(SIGN_IDENTITY=- NOTARY_PROFILE=-)
  else
    flags+=(NOTARY_PROFILE="$notary_profile")
  fi
  without_make_flags "${MAKE:-make}" --no-print-directory dmg "${flags[@]}"
fi
[[ -f "$dmg" ]] || fail "no disk image $dmg: make dmg VERSION=$version builds it"
[[ -f "$archive" ]] || fail "no archive of the service $archive: make dmg VERSION=$version builds it"
if [[ -n "$published" && "$published" != "$(md5 -q "$dmg")" ]]; then
  fail "Hubloo-$version.dmg in the bucket differs from $dmg: publish a higher version"
fi
if [[ -n "$archive_published" && "$archive_published" != "$(md5 -q "$archive")" ]]; then
  fail "hubloo-service-$version.zip in the bucket differs from $archive: publish a higher version"
fi

# The app the disk image holds, as a colleague would install it.
mkdir "$work/volume"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$work/volume" "$dmg"
mounted="$work/volume"
app="$work/volume/Hubloo.app"
[[ -d "$app" ]] || fail "$dmg holds no Hubloo.app"
info() {
  plutil -extract "$1" raw "$app/Contents/Info.plist" 2>/dev/null || true
}
if [[ "$(info CFBundleShortVersionString)" != "$version" || "$(info CFBundleVersion)" != "$version" ]]; then
  fail "the app of $dmg is version $(info CFBundleShortVersionString) ($(info CFBundleVersion)), not $version"
fi
[[ "$(info SUFeedURL)" == "$feed_url" ]] ||
  fail "the app reads its updates from '$(info SUFeedURL)', not $feed_url: it would never see the next release"
app_key="$(info SUPublicEDKey)"
[[ "$app_key" == "$SPARKLE_PUBLIC_ED_KEY" ]] ||
  fail "the app holds the public Sparkle key '$app_key', not SPARKLE_PUBLIC_ED_KEY"

# developer_id code: whether the code is signed with a Developer ID Application certificate.
developer_id() {
  local details
  details="$(codesign -dvv "$1" 2>&1 || true)"
  grep -q '^Authority=Developer ID Application: ' <<<"$details"
}
if $ad_hoc; then
  echo "signature, notarization and Gatekeeper not checked: --ad-hoc"
else
  codesign --verify --deep --strict "$app" || fail "the signature of the app is broken"
  developer_id "$app" || fail "the app is not signed with a Developer ID Application certificate"
  developer_id "$dmg" || fail "$dmg is not signed with a Developer ID Application certificate"
  xcrun stapler validate "$app" >/dev/null || fail "the app carries no notarization ticket (stapler validate)"
  xcrun stapler validate "$dmg" >/dev/null || fail "$dmg carries no notarization ticket (stapler validate)"
  spctl --assess --type execute "$app" || fail "Gatekeeper rejects the app (spctl --assess)"
  spctl --assess --type open --context context:primary-signature "$dmg" ||
    fail "Gatekeeper rejects $dmg (spctl --assess)"
  echo "signed with a Developer ID, notarized, stapled, accepted by Gatekeeper"
fi

# The archive of the service holds the very binaries the app embeds, which read the feed of the
# archives with the public key of the app.
mkdir "$work/service"
ditto -x -k "$archive" "$work/service"
[[ "$(cd "$work/service" && find . -mindepth 1 | sort | paste -s -d ' ' -)" == "./hubloo ./hubloo-runner" ]] ||
  fail "$archive holds something else than hubloo and hubloo-runner"
for name in hubloo hubloo-runner; do
  cmp -s "$work/service/$name" "$app/Contents/Helpers/$name" || fail "the $name of $archive is not the one the app embeds"
  if ! $ad_hoc; then
    codesign --verify --strict "$work/service/$name" || fail "the signature of the $name of $archive is broken"
    developer_id "$work/service/$name" || fail "the $name of $archive is not signed with a Developer ID Application certificate"
  fi
done
grep -qF "$service_feed_url" "$work/service/hubloo" ||
  fail "the service does not read its updates from $service_feed_url: hubloo update would never see the next release"
grep -qF "$SPARKLE_PUBLIC_ED_KEY" "$work/service/hubloo" ||
  fail "the service does not hold SPARKLE_PUBLIC_ED_KEY: hubloo update would refuse the next release"
if ! $ad_hoc; then
  # The team the service requires of the code of an update is the one that signs it; the
  # signature names the team too, so it is searched for in the code alone.
  team="$(codesign -dv "$work/service/hubloo" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [[ "$team" =~ ^[A-Z0-9]{10}$ ]] || fail "the service of $archive is signed by no team"
  cp "$work/service/hubloo" "$work/unsigned"
  codesign --remove-signature "$work/unsigned" || fail "codesign cannot read the code of the service"
  grep -qF "$team" "$work/unsigned" ||
    fail "the service does not require the team $team that signs it of the code of an update: hubloo update would refuse the next release"
fi
echo "the archive of the service holds the binaries of the app, reading $service_feed_url"
hdiutil detach -quiet "$mounted"
mounted=""

# The notes start after the last tag of a release, which each publication leaves on its commit.
"$GIT_CLIFF" --unreleased --tag "$tag" --strip all --output dist/CHANGELOG.md

# appcast file feed: writes the signed feed of the file, as release-appcast.sh does, then checks the
# feed and the file as Sparkle and hubloo update do, with the public key of the app.
appcast() {
  local file="$1" feed="$2"
  if [[ -n "$sparkle_private_key" ]]; then
    SPARKLE_ED_PRIVATE_KEY="$sparkle_private_key" SPARKLE_DOWNLOAD_URL="$updates_url" \
      scripts/release-appcast.sh "$file" "$version" dist/CHANGELOG.md "$feed"
  else
    SPARKLE_KEY_ACCOUNT="$sparkle_account" SPARKLE_DOWNLOAD_URL="$updates_url" \
      scripts/release-appcast.sh "$file" "$version" dist/CHANGELOG.md "$feed"
  fi
  local signature length
  signature="$(sed -n 's/^edSignature: //p' "$feed")"
  length="$(sed -n 's/^length: //p' "$feed")"
  [[ -n "$signature" && -n "$length" ]] || fail "$feed is not signed"
  ed_verify "$app_key" "$signature" "$feed" "$length" || fail "the signature of $feed does not match the public key of the app"
  attribute() {
    { grep -o "$1=\"[^\"]*\"" "$feed" || true; } | head -n 1 | cut -d '"' -f 2
  }
  [[ "$(attribute url)" == "$updates_url/$(basename "$file")" ]] ||
    fail "$feed names $(attribute url), not $updates_url/$(basename "$file")"
  [[ "$(attribute length)" == "$(stat -f %z "$file")" ]] || fail "$feed gives another length than $file's"
  ed_verify "$app_key" "$(attribute sparkle:edSignature)" "$file" ||
    fail "the signature of $file in $feed does not match the public key of the app"
}
appcast "$dmg" dist/appcast.xml
appcast "$archive" dist/service-appcast.xml
echo "feeds, disk image and archive signed with the key of the app"

# The order of the uploads: a feed names only a file already in the bucket, and the feed of the app,
# whose version the next publication compares with, goes last.
files=("$dmg" "$archive" "$dmg" "$archive" dist/service-appcast.xml dist/appcast.xml)
keys=("${prefix}Hubloo-$version.dmg" "${prefix}hubloo-service-$version.zip" "${prefix}Hubloo-latest.dmg"
  "${prefix}hubloo-service-latest.zip" "${prefix}service-appcast.xml" "${prefix}appcast.xml")
immutable="public, max-age=31536000, immutable"
caches=("$immutable" "$immutable" no-cache no-cache no-cache no-cache)
types=(application/x-apple-diskimage application/zip application/x-apple-diskimage application/zip application/xml
  application/xml)
already=("$published" "$archive_published" "" "" "" "")
echo "uploads to the bucket $bucket at $endpoint, in this order:"
for i in "${!files[@]}"; do
  if [[ -n "${already[i]}" ]]; then
    echo "  ${keys[i]}: in the bucket already, the same"
    continue
  fi
  echo "  ${files[i]} -> ${keys[i]}, Cache-Control: ${caches[i]}, served at $updates_url/${keys[i]#"$prefix"}"
done
if $dry_run; then
  echo "dry run: nothing uploaded"
  exit 0
fi

for i in "${!files[@]}"; do
  if [[ -n "${already[i]}" ]]; then
    continue
  fi
  digest="$(shasum -a 256 "${files[i]}" | cut -d ' ' -f 1)"
  status="$(s3 PUT "/${keys[i]}" --upload-file "${files[i]}" --header "Cache-Control: ${caches[i]}" \
    --header "Content-Type: ${types[i]}" --header "x-amz-content-sha256: $digest")" ||
    fail "the upload of ${keys[i]} failed"
  [[ "$status" == 200 ]] || fail "the upload of ${keys[i]} failed with HTTP $status: $(s3_error)"
  echo "uploaded ${keys[i]}"
done

for url in "$service_feed_url" "$feed_url"; do
  status="$(public "$url" "$work/published.xml")" || status=000
  if [[ "$status" == 200 ]] && grep -q "<sparkle:version>$version</sparkle:version>" "$work/published.xml"; then
    echo "the live feed $url offers $version"
  else
    echo "warning: the live feed $url does not offer $version yet (HTTP $status): a cache may still hold the last one" >&2
  fi
done
git tag "$tag" 2>/dev/null || true
echo "published $version, tagged $tag here; first installs: $updates_url/Hubloo-latest.dmg, and on a Mac without a screen $updates_url/hubloo-service-latest.zip"
