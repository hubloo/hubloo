#!/usr/bin/env bash
# Tests scripts/release-publish.sh, and scripts/release-appcast.sh it drives, against fakes of the
# tools that build, sign, notarize, mount and upload, which stand first on the PATH; and
# scripts/release-service-settings.sh and scripts/release-service.sh, which make dmg runs. Each test runs
# in a repository of its own, a temporary copy of the two scripts, and its bucket is a folder: the
# fake curl serves the public URL from it and writes the uploads into it. The tests never reach the
# network nor a keychain, and never touch the dist/ of this repository.
#
#   scripts/release-publish_test.sh [test_name…]
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
# The make and the xmllint of the system, before the fake ones stand first on the PATH.
real_make="$(command -v make)"
FAKE_REAL_XMLLINT="$(command -v xmllint)"
export FAKE_REAL_XMLLINT
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
fakes="$root/fakes"
mkdir "$fakes"

# The throwaway keys of the tests: two Sparkle key pairs, and the credentials of the bucket.
keypair() {
  swift -e 'import CryptoKit; let k = Curve25519.Signing.PrivateKey()
print(k.rawRepresentation.base64EncodedString()); print(k.publicKey.rawRepresentation.base64EncodedString())'
}
{
  read -r PRIVATE
  read -r PUBLIC
} < <(keypair)
{
  read -r OTHER_PRIVATE
  read -r OTHER_PUBLIC
} < <(keypair)
ID=0123456789abcdef0123456789abcdef
SECRET=5ec7e75ec7e75ec7e75ec7e75ec7e75ec7e75ec7e75ec7e75ec7e75ec7e75ec7

cat >"$fakes/make" <<'EOF'
#!/usr/bin/env bash
# make mac-project creates the project; make dmg packages a fake app as dist/Hubloo-<version>.dmg,
# a tar archive the fake hdiutil mounts, and its service as dist/hubloo-service-<version>.zip. The
# service reads the feed next to the one of the app, or FAKE_SERVICE_FEED_URL, and requires the team
# EXAMPLE000 of the code of an update, or FAKE_COMPILED_TEAM; FAKE_NO_ARCHIVE
# makes no archive, FAKE_ARCHIVE_DIFFERS one whose service is not the app's, FAKE_ARCHIVE_EXTRA
# one that holds more.
set -euo pipefail
echo "make $*" >>"$FAKE_LOG"
target=""
for argument in "$@"; do
  case "$argument" in
    --*) ;;
    *=*) export "${argument%%=*}=${argument#*=}" ;;
    *) target="$argument" ;;
  esac
done
case "$target" in
  mac-project) mkdir -p apps/mac/Hubloo.xcodeproj ;;
  dmg)
    stage="$(mktemp -d)"
    mkdir -p "$stage/Hubloo.app/Contents"
    cat >"$stage/Hubloo.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key><string>${FAKE_APP_VERSION:-$VERSION}</string>
  <key>CFBundleVersion</key><string>${FAKE_APP_VERSION:-$VERSION}</string>
  <key>SUFeedURL</key><string>${FAKE_APP_FEED_URL:-$SPARKLE_FEED_URL}</string>
  <key>SUPublicEDKey</key><string>${FAKE_APP_PUBLIC_KEY:-$SPARKLE_PUBLIC_ED_KEY}</string>
</dict>
</plist>
PLIST
    # Every build differs, as its signature does.
    head -c 4096 /dev/urandom >"$stage/Hubloo.app/Contents/payload"
    helpers="$stage/Hubloo.app/Contents/Helpers"
    mkdir -p "$helpers"
    feed="${FAKE_SERVICE_FEED_URL:-${SPARKLE_FEED_URL%/*}/service-appcast.xml}"
    { printf 'hubloo %s reads %s with %s for %s\n' "$VERSION" "$feed" "$SPARKLE_PUBLIC_ED_KEY" \
      "${FAKE_COMPILED_TEAM:-EXAMPLE000}" && head -c 1024 /dev/urandom; } >"$helpers/hubloo"
    { printf 'hubloo-runner %s\n' "$VERSION" && head -c 1024 /dev/urandom; } >"$helpers/hubloo-runner"
    mkdir -p dist
    tar -cf "dist/Hubloo-$VERSION.dmg" -C "$stage" Hubloo.app
    if [[ -z "${FAKE_NO_ARCHIVE:-}" ]]; then
      mkdir "$stage/service"
      cp "$helpers/hubloo" "$helpers/hubloo-runner" "$stage/service/"
      [[ -z "${FAKE_ARCHIVE_DIFFERS:-}" ]] || echo other >>"$stage/service/hubloo"
      [[ -z "${FAKE_ARCHIVE_EXTRA:-}" ]] || echo more >"$stage/service/README"
      rm -f "dist/hubloo-service-$VERSION.zip"
      ditto -c -k --norsrc --noextattr "$stage/service" "dist/hubloo-service-$VERSION.zip"
    fi
    rm -rf "$stage"
    ;;
  *)
    echo "fake make: unexpected target $target" >&2
    exit 2
    ;;
esac
EOF

cat >"$fakes/xcodebuild" <<'EOF'
#!/usr/bin/env bash
# Prints the build settings of FAKE_SETTINGS.
echo "xcodebuild $*" >>"$FAKE_LOG"
cat "${FAKE_SETTINGS:-/dev/null}"
EOF

cat >"$fakes/hdiutil" <<'EOF'
#!/usr/bin/env bash
# attach extracts the tar archive of the fake disk image at its mountpoint; detach empties it.
set -euo pipefail
echo "hdiutil $*" >>"$FAKE_LOG"
command="$1"
shift
mountpoint=""
last=""
while (($#)); do
  case "$1" in
    -mountpoint)
      mountpoint="$2"
      shift 2
      ;;
    *)
      last="$1"
      shift
      ;;
  esac
done
case "$command" in
  attach) tar -xf "$last" -C "$mountpoint" ;;
  detach) rm -rf "${last:?}/Hubloo.app" ;;
  *) exit 2 ;;
esac
EOF

cat >"$fakes/codesign" <<'EOF'
#!/usr/bin/env bash
# Signed with a Developer ID, or as FAKE_SIGNATURE says (adhoc, broken); a disk image as
# FAKE_DMG_SIGNATURE says. A binary is signed as the service or the runner its name says, or as
# FAKE_IDENTIFIER, by the team of the Developer ID; the runner holds allow-jit unless FAKE_NO_JIT.
# --remove-signature leaves a binary as it is: none holds a signature.
echo "codesign $*" >>"$FAKE_LOG"
path="${*: -1}"
signature="${FAKE_SIGNATURE:-developer-id}"
if [[ "$path" == *.dmg ]]; then
  signature="${FAKE_DMG_SIGNATURE:-$signature}"
fi
case "$1" in
  --verify) [[ "$signature" != broken ]] ;;
  -dvv)
    if [[ "$signature" == adhoc ]]; then
      echo "Signature=adhoc" >&2
    else
      echo "Authority=Developer ID Application: Example (EXAMPLE000)" >&2
      echo "Authority=Developer ID Certification Authority" >&2
    fi
    ;;
  -dv)
    case "$(basename "$path")" in
      hubloo) echo "Identifier=${FAKE_IDENTIFIER:-com.hubloo.service}" >&2 ;;
      hubloo-runner) echo "Identifier=com.hubloo.runner" >&2 ;;
    esac
    if [[ "$signature" == adhoc ]]; then
      echo "TeamIdentifier=not set" >&2
    else
      echo "TeamIdentifier=EXAMPLE000" >&2
    fi
    ;;
  --remove-signature) ;;
  -d)
    [[ -n "${FAKE_NO_JIT:-}" ]] || echo '<plist><dict><key>com.apple.security.cs.allow-jit</key><true/></dict></plist>'
    ;;
  *) exit 2 ;;
esac
EOF

cat >"$fakes/lipo" <<'EOF'
#!/usr/bin/env bash
echo "${FAKE_ARCHS:-arm64}"
EOF

cat >"$fakes/spctl" <<'EOF'
#!/usr/bin/env bash
echo "spctl $*" >>"$FAKE_LOG"
if [[ "${FAKE_SPCTL_STATUS:-0}" != 0 ]]; then
  echo "${*: -1}: rejected" >&2
fi
exit "${FAKE_SPCTL_STATUS:-0}"
EOF

cat >"$fakes/xcrun" <<'EOF'
#!/usr/bin/env bash
# stapler validate only: notarytool never runs in a test.
echo "xcrun $*" >>"$FAKE_LOG"
[[ "$1 $2" == "stapler validate" ]] || exit 2
if [[ "${FAKE_STAPLER_STATUS:-0}" != 0 ]]; then
  echo "${*: -1} does not have a ticket stapled to it." >&2
fi
exit "${FAKE_STAPLER_STATUS:-0}"
EOF

cat >"$fakes/security" <<'EOF'
#!/usr/bin/env bash
# find-generic-password -s service -a account -w: the file FAKE_KEYCHAIN/service/account.
set -euo pipefail
[[ "$1" == find-generic-password ]] || exit 2
service="$3"
account="$5"
echo "security find-generic-password -s $service -a $account" >>"$FAKE_LOG"
if [[ -f "$FAKE_KEYCHAIN/$service/$account" ]]; then
  cat "$FAKE_KEYCHAIN/$service/$account"
  echo
else
  echo "security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain." >&2
  exit 44
fi
EOF

cat >"$fakes/sign_update" <<'EOF'
#!/usr/bin/env bash
# Signs as Sparkle's sign_update does, with the key of --ed-key-file or of the fake keychain
# (FAKE_KEYCHAIN/sparkle/<account>): -p prints the signature, a feed gets it embedded at its end.
set -euo pipefail
key=""
print=false
file=""
while (($#)); do
  case "$1" in
    --ed-key-file)
      [[ "$2" == - ]] || exit 2
      key="$(cat)"
      shift 2
      ;;
    --account)
      echo "sign_update --account $2" >>"$FAKE_LOG"
      key="$(cat "$FAKE_KEYCHAIN/sparkle/$2" 2>/dev/null)" || {
        echo "no key for the account $2 in the keychain" >&2
        exit 1
      }
      shift 2
      ;;
    -p)
      print=true
      shift
      ;;
    *)
      file="$1"
      shift
      ;;
  esac
done
signature="$(printf '%s' "$key" | swift -e '
import CryptoKit
import Foundation

let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
guard let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed),
  let data = FileManager.default.contents(atPath: CommandLine.arguments[1]),
  let signature = try? key.signature(for: data)
else { exit(1) }
print(signature.base64EncodedString())
' "$file")"
if $print; then
  echo "$signature"
else
  length="$(stat -f %z "$file")"
  printf '<!-- sparkle-signatures:\nedSignature: %s\nlength: %s\n-->\n' "$signature" "$length" >>"$file"
fi
EOF

cat >"$fakes/xmllint" <<'EOF'
#!/usr/bin/env bash
# The xmllint of the system, behind the check of the environment every fake makes.
exec "$FAKE_REAL_XMLLINT" "$@"
EOF

cat >"$fakes/git-cliff" <<'EOF'
#!/usr/bin/env bash
echo "git-cliff $*" >>"$FAKE_LOG"
while (($#)); do
  if [[ "$1" == --output ]]; then
    printf '### release\n\n- feat: a change that ends a CDATA section ]]>\n' >"$2"
  fi
  shift
done
EOF

cat >"$fakes/curl" <<'EOF'
#!/usr/bin/env bash
# The bucket: FAKE_BUCKET is its root. A request signed with --aws-sigv4 to
# FAKE_ENDPOINT/FAKE_BUCKET_NAME lists it or writes an object, with the credentials
# FAKE_R2_CREDENTIALS only, and fails the upload of FAKE_FAIL_PUT; any other request reads it at
# FAKE_PUBLIC_HOST, or answers FAKE_PUBLIC_STATUS.
set -euo pipefail
config=false
sigv4=""
method=GET
upload=""
output=/dev/null
writeout=""
head=false
url=""
headers=()
while (($#)); do
  case "$1" in
    --config)
      [[ "$2" == - ]] || exit 2
      config=true
      shift 2
      ;;
    --aws-sigv4) sigv4="$2" && shift 2 ;;
    --request) method="$2" && shift 2 ;;
    --upload-file) upload="$2" && shift 2 ;;
    --header) headers+=("$2") && shift 2 ;;
    --output) output="$2" && shift 2 ;;
    --write-out) writeout="$2" && shift 2 ;;
    --retry | --max-time) shift 2 ;;
    --head) head=true && shift ;;
    --silent | --show-error) shift ;;
    -*)
      echo "fake curl: unexpected option $1" >&2
      exit 2
      ;;
    *) url="$1" && shift ;;
  esac
done
[[ "$writeout" == '%{http_code}' ]] || exit 2
header() {
  local h
  for h in ${headers[@]+"${headers[@]}"}; do
    if [[ "$h" == "$1: "* ]]; then
      echo "${h#*: }"
    fi
  done
}
error() {
  printf '<?xml version="1.0" encoding="UTF-8"?><Error><Code>%s</Code><Message>%s</Message></Error>' "$2" "$3" >"$output"
  printf '%s' "$1"
  exit 0
}

if [[ -n "$sigv4" ]]; then
  [[ "$sigv4" == aws:amz:auto:s3 ]] && $config || exit 2
  user="$(cat)"
  base="$FAKE_ENDPOINT/$FAKE_BUCKET_NAME"
  [[ "$url" == "$base"* ]] || error 404 NoSuchBucket "The specified bucket does not exist."
  if [[ "$user" != "user = \"$FAKE_R2_CREDENTIALS\"" ]]; then
    echo "s3 $method refused" >>"$FAKE_LOG"
    error 403 SignatureDoesNotMatch "The request signature we calculated does not match the signature you provided."
  fi
  path="${url#"$base"}"
  echo "s3 $method $path" >>"$FAKE_LOG"
  case "$method:$path" in
    "GET:?list-type=2&max-keys=1")
      echo '<ListBucketResult/>' >"$output"
      printf 200
      ;;
    PUT:/*)
      key="${path#/}"
      [[ "$(header x-amz-content-sha256)" == "$(shasum -a 256 "$upload" | cut -d ' ' -f 1)" ]] ||
        error 400 BadDigest "The SHA-256 you specified did not match the calculated checksum."
      [[ "$key" != "${FAKE_FAIL_PUT:-}" ]] || error 403 AccessDenied "Access Denied"
      mkdir -p "$(dirname "$FAKE_BUCKET/$key")"
      cp "$upload" "$FAKE_BUCKET/$key"
      echo "$key|$(header Cache-Control)|$(header Content-Type)" >>"$FAKE_UPLOADS"
      : >"$output"
      printf 200
      ;;
    *) exit 2 ;;
  esac
  exit 0
fi

if [[ "$url" != "$FAKE_PUBLIC_HOST/"* ]]; then
  echo "curl: (6) Could not resolve host" >&2
  printf 000
  exit 6
fi
key="${url#"$FAKE_PUBLIC_HOST/"}"
echo "public $($head && echo HEAD || echo GET) $key" >>"$FAKE_LOG"
[[ -z "${FAKE_PUBLIC_STATUS:-}" ]] || error "$FAKE_PUBLIC_STATUS" Unauthorized "Public access is off."
[[ -f "$FAKE_BUCKET/$key" ]] || error 404 NoSuchKey "The specified key does not exist."
if $head; then
  printf 'HTTP/2 200\r\netag: "%s"\r\ncontent-length: %s\r\n\r\n' "$(md5 -q "$FAKE_BUCKET/$key")" \
    "$(stat -f %z "$FAKE_BUCKET/$key")" >"$output"
else
  cp "$FAKE_BUCKET/$key" "$output"
fi
printf 200
EOF
# Every fake tells when a secret reached its environment: the scripts hand the private key to
# sign_update on its standard input, and the credentials to curl.
for fake in "$fakes"/*; do
  # shellcheck disable=SC2016 # the line runs in the fake, which expands it
  sed -i '' '1a\
if env | grep -qE "^(SPARKLE_ED_PRIVATE_KEY|R2_ACCESS_KEY_ID|R2_SECRET_ACCESS_KEY)="; then echo "$(basename "$0") saw a secret" >>"$FAKE_LOG"; fi
' "$fake"
done
chmod +x "$fakes"/*

# feed version [folder]: the live feed of the bucket, offering the version.
feed() {
  mkdir -p "$FAKE_BUCKET/${2:-.}"
  cat >"$FAKE_BUCKET/${2:-.}/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel><item><sparkle:version>$1</sparkle:version></item></channel>
</rss>
EOF
}

# setup name: a repository holding the scripts and committed, a bucket whose live feed offers
# 1.2.2, and the environment of a publication that succeeds.
setup() {
  local test="$root/$1"
  repo="$test/repo"
  mkdir -p "$repo/scripts" "$repo/apps/mac/Hubloo.xcodeproj"
  cp "$scripts/release-publish.sh" "$scripts/release-appcast.sh" "$scripts/release-service.sh" \
    "$scripts/release-service-settings.sh" "$repo/scripts/"
  printf 'dist/\n' >"$repo/.gitignore"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  git -C "$repo" init -q
  git -C "$repo" add -A
  git -C "$repo" -c user.name=test -c user.email=test@example.test commit -qm "feat(release): publish"

  export FAKE_LOG="$test/calls.log" FAKE_UPLOADS="$test/uploads.log" FAKE_BUCKET="$test/bucket" \
    FAKE_KEYCHAIN="$test/keychain"
  : >"$FAKE_LOG"
  : >"$FAKE_UPLOADS"
  mkdir -p "$FAKE_BUCKET" "$FAKE_KEYCHAIN"
  feed 1.2.2
  export FAKE_ENDPOINT=https://account.r2.example.test FAKE_BUCKET_NAME=hubloo-test \
    FAKE_PUBLIC_HOST=https://updates.example.test FAKE_R2_CREDENTIALS="$ID:$SECRET"

  unset MAKE SIGN_UPDATE GIT_CLIFF R2_KEYCHAIN_SERVICE SPARKLE_KEY_ACCOUNT HUBLOO_NOTARY_PROFILE
  export HUBLOO_R2_BUCKET=hubloo-test HUBLOO_R2_ENDPOINT=https://account.r2.example.test \
    HUBLOO_UPDATES_URL=https://updates.example.test SPARKLE_FEED_URL=https://updates.example.test/appcast.xml \
    SPARKLE_PUBLIC_ED_KEY="$PUBLIC" NOTARY_PROFILE=test-notary R2_ACCESS_KEY_ID="$ID" \
    R2_SECRET_ACCESS_KEY="$SECRET" SPARKLE_ED_PRIVATE_KEY="$PRIVATE"
}

# publish argument…: runs the script, keeping its output and its exit status.
publish() {
  output="$(cd "$repo" && PATH="$fakes:$PATH" scripts/release-publish.sh "$@" 2>&1)" && status=0 || status=$?
  printf '%s\n' "$output"
}

die() {
  echo "  $*" >&2
  exit 1
}
expect_status() {
  [[ "$status" == "$1" ]] || die "exit status $status, expected $1"
}
expect_output() {
  grep -qF -- "$1" <<<"$output" || die "the output lacks: $1"
}
expect_refused() {
  expect_status 1
  expect_output "$1"
  [[ ! -s "$FAKE_UPLOADS" ]] || die "uploaded: $(cat "$FAKE_UPLOADS")"
  ! git -C "$repo" rev-parse -q --verify refs/tags/v1.2.3 >/dev/null || die "tagged v1.2.3"
}
expect_not_built() {
  ! grep -q '^make .*dmg' "$FAKE_LOG" || die "built the disk image"
}
# expect_uploads key…: the keys uploaded, in that order.
expect_uploads() {
  local uploaded expected="$*"
  uploaded="$(cut -d '|' -f 1 "$FAKE_UPLOADS" | tr '\n' ' ')"
  [[ "$uploaded" == "$expected " ]] || die "uploaded: $uploaded, expected: $expected"
}
expect_no_secret() {
  local secret
  for secret in "$SECRET" "$ID" "$PRIVATE"; do
    ! grep -qF -- "$secret" <<<"$output" || die "a secret was printed"
    ! grep -qF -- "$secret" "$FAKE_LOG" || die "a secret reached the arguments of a tool"
  done
  ! grep -q 'saw a secret' "$FAKE_LOG" || die "a secret reached the environment of a tool: $(grep 'saw a secret' "$FAKE_LOG")"
}

test_publishes_the_disk_image_then_the_latest_copy_then_the_feed() {
  printf 'old' >"$FAKE_BUCKET/Hubloo-1.2.2.dmg"
  publish 1.2.3
  expect_status 0
  expect_uploads Hubloo-1.2.3.dmg hubloo-service-1.2.3.zip Hubloo-latest.dmg hubloo-service-latest.zip service-appcast.xml appcast.xml
  grep -qx 'Hubloo-1.2.3.dmg|public, max-age=31536000, immutable|application/x-apple-diskimage' "$FAKE_UPLOADS" ||
    die "the versioned disk image is not cached as immutable"
  grep -qx 'Hubloo-latest.dmg|no-cache|application/x-apple-diskimage' "$FAKE_UPLOADS" ||
    die "the latest copy is cached"
  grep -qx 'appcast.xml|no-cache|application/xml' "$FAKE_UPLOADS" || die "the feed is cached"
  grep -qx 'hubloo-service-1.2.3.zip|public, max-age=31536000, immutable|application/zip' "$FAKE_UPLOADS" ||
    die "the versioned archive is not cached as immutable"
  grep -qx 'hubloo-service-latest.zip|no-cache|application/zip' "$FAKE_UPLOADS" || die "the latest archive is cached"
  grep -qx 'service-appcast.xml|no-cache|application/xml' "$FAKE_UPLOADS" || die "the feed of the service is cached"
  cmp -s "$FAKE_BUCKET/Hubloo-1.2.3.dmg" "$FAKE_BUCKET/Hubloo-latest.dmg" || die "the latest copy differs"
  cmp -s "$FAKE_BUCKET/hubloo-service-1.2.3.zip" "$FAKE_BUCKET/hubloo-service-latest.zip" ||
    die "the latest archive differs"
  grep -q '<sparkle:version>1.2.3</sparkle:version>' "$FAKE_BUCKET/service-appcast.xml" ||
    die "the feed of the service does not offer 1.2.3"
  grep -q 'url="https://updates.example.test/hubloo-service-1.2.3.zip"' "$FAKE_BUCKET/service-appcast.xml" ||
    die "the feed of the service names another archive"
  grep -q '^edSignature: ' "$FAKE_BUCKET/service-appcast.xml" || die "the feed of the service is not signed"
  [[ "$(cat "$FAKE_BUCKET/Hubloo-1.2.2.dmg")" == old ]] || die "the disk image of 1.2.2 is gone"
  grep -q '<sparkle:version>1.2.3</sparkle:version>' "$FAKE_BUCKET/appcast.xml" || die "the feed does not offer 1.2.3"
  grep -q 'url="https://updates.example.test/Hubloo-1.2.3.dmg"' "$FAKE_BUCKET/appcast.xml" ||
    die "the feed names another disk image"
  ! grep -q fullReleaseNotesLink "$FAKE_BUCKET/appcast.xml" || die "the feed links to GitHub release notes"
  expect_output "the live feed https://updates.example.test/appcast.xml offers 1.2.3"
  expect_output "the live feed https://updates.example.test/service-appcast.xml offers 1.2.3"
  expect_output "first installs: https://updates.example.test/Hubloo-latest.dmg, and on a Mac without a screen https://updates.example.test/hubloo-service-latest.zip"
  [[ "$(git -C "$repo" rev-parse v1.2.3)" == "$(git -C "$repo" rev-parse HEAD)" ]] || die "v1.2.3 is not tagged"
  grep -q '^make --no-print-directory dmg VERSION=1.2.3 .*SPARKLE_FEED_URL=https://updates.example.test/appcast.xml NOTARY_PROFILE=test-notary$' \
    "$FAKE_LOG" || die "make dmg ran otherwise: $(grep '^make' "$FAKE_LOG")"
  grep -q '^git-cliff --unreleased --tag v1.2.3 --strip all --output dist/CHANGELOG.md$' "$FAKE_LOG" ||
    die "git-cliff ran otherwise"
  expect_no_secret
}

test_dry_run_prints_the_uploads_and_uploads_nothing() {
  publish --dry-run 1.2.3
  expect_status 0
  [[ ! -s "$FAKE_UPLOADS" ]] || die "uploaded: $(cat "$FAKE_UPLOADS")"
  ! grep -q '^s3 PUT' "$FAKE_LOG" || die "sent a PUT"
  [[ "$(grep -c ' -> ' <<<"$output")" == 6 ]] || die "the plan has not six uploads"
  [[ "$(grep ' -> ' <<<"$output" | head -n 1)" == "  dist/Hubloo-1.2.3.dmg -> Hubloo-1.2.3.dmg, Cache-Control: public, max-age=31536000, immutable, served at https://updates.example.test/Hubloo-1.2.3.dmg" ]] ||
    die "the first upload is not the versioned disk image"
  [[ "$(grep ' -> ' <<<"$output" | sed -n 2p)" == "  dist/hubloo-service-1.2.3.zip -> hubloo-service-1.2.3.zip, Cache-Control: public, max-age=31536000, immutable, served at https://updates.example.test/hubloo-service-1.2.3.zip" ]] ||
    die "the second upload is not the versioned archive"
  [[ "$(grep ' -> ' <<<"$output" | sed -n 3p)" == "  dist/Hubloo-1.2.3.dmg -> Hubloo-latest.dmg, Cache-Control: no-cache, served at https://updates.example.test/Hubloo-latest.dmg" ]] ||
    die "the third upload is not the latest copy"
  [[ "$(grep ' -> ' <<<"$output" | sed -n 4p)" == "  dist/hubloo-service-1.2.3.zip -> hubloo-service-latest.zip, Cache-Control: no-cache, served at https://updates.example.test/hubloo-service-latest.zip" ]] ||
    die "the fourth upload is not the latest archive"
  [[ "$(grep ' -> ' <<<"$output" | sed -n 5p)" == "  dist/service-appcast.xml -> service-appcast.xml, Cache-Control: no-cache, served at https://updates.example.test/service-appcast.xml" ]] ||
    die "the fifth upload is not the feed of the service"
  [[ "$(grep ' -> ' <<<"$output" | sed -n 6p)" == "  dist/appcast.xml -> appcast.xml, Cache-Control: no-cache, served at https://updates.example.test/appcast.xml" ]] ||
    die "the last upload is not the feed of the app"
  expect_output "uploads to the bucket hubloo-test at https://account.r2.example.test, in this order:"
  expect_output "dry run: nothing uploaded"
  grep -q '<sparkle:version>1.2.2</sparkle:version>' "$FAKE_BUCKET/appcast.xml" || die "the live feed changed"
  ! git -C "$repo" rev-parse -q --verify refs/tags/v1.2.3 >/dev/null || die "a dry run tagged v1.2.3"
  [[ -f "$repo/dist/appcast.xml" && -f "$repo/dist/service-appcast.xml" ]] || die "no feeds in dist/"
  expect_no_secret
}

test_dry_run_goes_without_credentials() {
  unset R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY
  publish --dry-run 1.2.3
  expect_status 0
  expect_output "not checked: no R2 credentials for this dry run"
  ! grep -q '^s3 ' "$FAKE_LOG" || die "reached the S3 API"
}

test_reads_the_credentials_from_the_keychain() {
  unset R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY
  mkdir -p "$FAKE_KEYCHAIN/hubloo-r2"
  printf '%s' "$ID" >"$FAKE_KEYCHAIN/hubloo-r2/access-key-id"
  printf '%s' "$SECRET" >"$FAKE_KEYCHAIN/hubloo-r2/secret-access-key"
  publish 1.2.3
  expect_status 0
  expect_uploads Hubloo-1.2.3.dmg hubloo-service-1.2.3.zip Hubloo-latest.dmg hubloo-service-latest.zip service-appcast.xml appcast.xml
  grep -q '^security find-generic-password -s hubloo-r2 -a secret-access-key$' "$FAKE_LOG" ||
    die "did not read the keychain"
  expect_no_secret
}

test_refuses_without_credentials() {
  unset R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY
  publish 1.2.3
  expect_refused "no R2 credentials"
  expect_not_built
}

test_refuses_credentials_the_bucket_rejects() {
  export R2_SECRET_ACCESS_KEY=0000
  publish 1.2.3
  expect_refused "the bucket hubloo-test refuses the R2 credentials (HTTP 403): SignatureDoesNotMatch"
  expect_not_built
}

test_refuses_a_tree_with_changes() {
  touch "$repo/untracked"
  publish 1.2.3
  expect_refused "the working tree has changes"
  rm "$repo/untracked"
  echo '# changed' >>"$repo/scripts/release-appcast.sh"
  publish 1.2.3
  expect_refused "the working tree has changes"
  expect_not_built
}

test_refuses_a_version_that_is_not_x_y_z() {
  local version
  for version in 1.2 v1.2.3 1.2.3-beta ""; do
    publish "$version"
    expect_refused "the version must be X.Y.Z"
  done
  expect_not_built
}

test_refuses_a_version_not_greater_than_the_live_feed() {
  feed 1.2.3
  publish 1.2.3
  expect_refused "1.2.3 is not greater than 1.2.3, the version of the live feed"
  feed 1.10.0
  publish --dry-run 1.9.0
  expect_refused "1.9.0 is not greater than 1.10.0"
  expect_not_built
  feed 1.9.0
  publish --dry-run 1.10.0
  expect_status 0
}

test_publishes_the_first_release_without_a_live_feed() {
  rm "$FAKE_BUCKET/appcast.xml"
  publish --dry-run 0.1.0
  expect_status 0
  expect_output "no live feed at https://updates.example.test/appcast.xml yet: the first release"
}

test_refuses_a_feed_it_cannot_read() {
  export FAKE_PUBLIC_STATUS=401
  publish 1.2.3
  expect_refused "HTTP 401 (is the public access of the bucket on?)"
  expect_not_built
}

test_refuses_an_app_not_signed_with_a_developer_id() {
  export FAKE_SIGNATURE=adhoc
  publish 1.2.3
  expect_refused "the app is not signed with a Developer ID Application certificate"
}

test_refuses_a_disk_image_not_signed_with_a_developer_id() {
  export FAKE_DMG_SIGNATURE=adhoc
  publish 1.2.3
  expect_refused "dist/Hubloo-1.2.3.dmg is not signed with a Developer ID Application certificate"
}

test_refuses_a_broken_signature() {
  export FAKE_SIGNATURE=broken
  publish 1.2.3
  expect_refused "the signature of the app is broken"
}

test_refuses_a_release_not_stapled() {
  export FAKE_STAPLER_STATUS=65
  publish 1.2.3
  expect_refused "the app carries no notarization ticket"
}

test_refuses_a_release_gatekeeper_rejects() {
  export FAKE_SPCTL_STATUS=3
  publish 1.2.3
  expect_refused "Gatekeeper rejects the app"
}

test_refuses_an_app_reading_another_feed() {
  export FAKE_APP_FEED_URL=https://elsewhere.example.test/appcast.xml
  publish 1.2.3
  expect_refused "the app reads its updates from 'https://elsewhere.example.test/appcast.xml', not https://updates.example.test/appcast.xml"
}

test_refuses_a_feed_url_other_than_the_public_url() {
  export SPARKLE_FEED_URL=https://updates.example.test/feed.xml
  publish 1.2.3
  expect_refused "SPARKLE_FEED_URL is https://updates.example.test/feed.xml, not https://updates.example.test/appcast.xml"
  expect_not_built
}

test_refuses_an_app_holding_another_public_key() {
  export FAKE_APP_PUBLIC_KEY="$OTHER_PUBLIC"
  publish 1.2.3
  expect_refused "the app holds the public Sparkle key '$OTHER_PUBLIC', not SPARKLE_PUBLIC_ED_KEY"
}

test_refuses_a_private_key_that_does_not_match() {
  export SPARKLE_ED_PRIVATE_KEY="$OTHER_PRIVATE"
  publish 1.2.3
  expect_refused "the private Sparkle key does not match SPARKLE_PUBLIC_ED_KEY"
  expect_not_built
  ! grep -qF -- "$OTHER_PRIVATE" <<<"$output" || die "the private key was printed"
}

test_signs_with_the_key_of_the_keychain() {
  unset SPARKLE_ED_PRIVATE_KEY
  mkdir -p "$FAKE_KEYCHAIN/sparkle"
  printf '%s' "$PRIVATE" >"$FAKE_KEYCHAIN/sparkle/ed25519"
  publish 1.2.3
  expect_status 0
  expect_uploads Hubloo-1.2.3.dmg hubloo-service-1.2.3.zip Hubloo-latest.dmg hubloo-service-latest.zip service-appcast.xml appcast.xml
  [[ "$(grep -c '^sign_update --account ed25519$' "$FAKE_LOG")" == 5 ]] ||
    die "did not sign the probe, the disk image, the archive and the feeds with the keychain"
  expect_no_secret
}

test_refuses_a_version_already_in_the_bucket() {
  printf 'earlier' >"$FAKE_BUCKET/Hubloo-1.2.3.dmg"
  publish 1.2.3
  expect_refused "Hubloo-1.2.3.dmg is in the bucket already"
  expect_not_built
}

test_finishes_an_interrupted_publication_without_building() {
  export FAKE_FAIL_PUT=appcast.xml
  publish 1.2.3
  expect_status 1
  expect_output "the upload of appcast.xml failed with HTTP 403: AccessDenied Access Denied"
  expect_uploads Hubloo-1.2.3.dmg hubloo-service-1.2.3.zip Hubloo-latest.dmg hubloo-service-latest.zip service-appcast.xml
  ! git -C "$repo" rev-parse -q --verify refs/tags/v1.2.3 >/dev/null || die "tagged a failed publication"
  unset FAKE_FAIL_PUT
  : >"$FAKE_UPLOADS"
  publish --no-build 1.2.3
  expect_status 0
  expect_output "Hubloo-1.2.3.dmg: in the bucket already, the same"
  expect_output "hubloo-service-1.2.3.zip: in the bucket already, the same"
  expect_uploads Hubloo-latest.dmg hubloo-service-latest.zip service-appcast.xml appcast.xml
  [[ "$(grep -c '^make .*dmg' "$FAKE_LOG")" == 1 ]] || die "built again"
  grep -q '<sparkle:version>1.2.3</sparkle:version>' "$FAKE_BUCKET/appcast.xml" || die "the feed does not offer 1.2.3"
}

test_refuses_to_replace_a_disk_image_with_other_bytes() {
  publish --dry-run 1.2.3
  expect_status 0
  printf 'other bytes' >"$FAKE_BUCKET/Hubloo-1.2.3.dmg"
  publish --no-build 1.2.3
  expect_refused "Hubloo-1.2.3.dmg in the bucket differs from dist/Hubloo-1.2.3.dmg"
}

test_refuses_no_build_without_a_disk_image() {
  publish --no-build 1.2.3
  expect_refused "no disk image dist/Hubloo-1.2.3.dmg"
  expect_not_built
}

test_dry_runs_an_ad_hoc_build() {
  unset NOTARY_PROFILE
  export FAKE_SIGNATURE=adhoc FAKE_STAPLER_STATUS=65 FAKE_SPCTL_STATUS=3
  publish --dry-run --ad-hoc 1.2.3
  expect_status 0
  expect_output "signature, notarization and Gatekeeper not checked: --ad-hoc"
  expect_output "bucket hubloo-test, not checked: --ad-hoc"
  expect_output "dry run: nothing uploaded"
  grep -q '^make .*dmg .* SIGN_IDENTITY=- NOTARY_PROFILE=-$' "$FAKE_LOG" || die "the build is not ad hoc"
  ! grep -qE '^(security|s3) ' "$FAKE_LOG" || die "an ad hoc dry run read the credentials or reached the bucket"
}

test_refuses_ad_hoc_without_dry_run() {
  publish --ad-hoc 1.2.3
  expect_refused "--ad-hoc goes with --dry-run only"
  expect_not_built
}

test_refuses_without_a_notarization_profile() {
  unset NOTARY_PROFILE
  publish 1.2.3
  expect_refused "no HUBLOO_NOTARY_PROFILE"
  expect_not_built
}

test_writes_the_objects_under_the_path_of_the_public_url() {
  rm "$FAKE_BUCKET/appcast.xml"
  feed 1.2.2 hubloo
  export HUBLOO_UPDATES_URL=https://updates.example.test/hubloo/ \
    SPARKLE_FEED_URL=https://updates.example.test/hubloo/appcast.xml
  publish 1.2.3
  expect_status 0
  expect_uploads hubloo/Hubloo-1.2.3.dmg hubloo/hubloo-service-1.2.3.zip hubloo/Hubloo-latest.dmg \
    hubloo/hubloo-service-latest.zip hubloo/service-appcast.xml hubloo/appcast.xml
  grep -q 'url="https://updates.example.test/hubloo/Hubloo-1.2.3.dmg"' "$FAKE_BUCKET/hubloo/appcast.xml" ||
    die "the feed names another disk image"
  grep -q 'url="https://updates.example.test/hubloo/hubloo-service-1.2.3.zip"' "$FAKE_BUCKET/hubloo/service-appcast.xml" ||
    die "the feed of the service names another archive"
}

test_reads_the_settings_from_the_build_settings() {
  unset HUBLOO_R2_BUCKET HUBLOO_R2_ENDPOINT HUBLOO_UPDATES_URL SPARKLE_FEED_URL SPARKLE_PUBLIC_ED_KEY NOTARY_PROFILE
  export FAKE_SETTINGS="$root/settings-$RANDOM"
  cat >"$FAKE_SETTINGS" <<EOF
Build settings for action build and target Hubloo:
    HUBLOO_NOTARY_PROFILE = test-notary
    HUBLOO_R2_BUCKET = hubloo-test
    HUBLOO_R2_ENDPOINT = https://account.r2.example.test
    HUBLOO_UPDATES_URL = https://updates.example.test
    SPARKLE_FEED_URL = https://updates.example.test/appcast.xml
    SPARKLE_PUBLIC_ED_KEY = $PUBLIC
EOF
  publish 1.2.3
  expect_status 0
  expect_uploads Hubloo-1.2.3.dmg hubloo-service-1.2.3.zip Hubloo-latest.dmg hubloo-service-latest.zip service-appcast.xml appcast.xml
  [[ "$(grep -c '^xcodebuild .*-showBuildSettings' "$FAKE_LOG")" == 1 ]] || die "did not read the settings once"
}

test_refuses_a_missing_setting() {
  unset HUBLOO_R2_BUCKET
  publish 1.2.3
  expect_refused "HUBLOO_R2_BUCKET is not set"
  expect_not_built
}

test_appcast_links_release_notes_on_github_only() {
  unset SPARKLE_ED_PRIVATE_KEY
  cd "$repo"
  printf 'a disk image' >"$root/Hubloo-1.0.0.dmg"
  printf '%s\n' '- notes' >"$root/notes.md"
  PATH="$fakes:$PATH" scripts/release-appcast.sh "$root/Hubloo-1.0.0.dmg" 1.0.0 "$root/notes.md" "$root/github.xml" >/dev/null
  grep -q '<sparkle:fullReleaseNotesLink>https://github.com/hubloo/hubloo/releases/tag/v1.0.0<' "$root/github.xml" ||
    die "a feed of the GitHub releases links no notes"
  ! grep -q edSignature "$root/github.xml" || die "signed without a key"
  SPARKLE_DOWNLOAD_URL=https://updates.example.test SPARKLE_KEY_ACCOUNT=ed25519 PATH="$fakes:$PATH" \
    scripts/release-appcast.sh "$root/Hubloo-1.0.0.dmg" 1.0.0 "$root/notes.md" "$root/bucket.xml" >/dev/null 2>&1 &&
    die "signed with a key the keychain lacks"
  mkdir -p "$FAKE_KEYCHAIN/sparkle"
  printf '%s' "$PRIVATE" >"$FAKE_KEYCHAIN/sparkle/ed25519"
  SPARKLE_DOWNLOAD_URL=https://updates.example.test SPARKLE_KEY_ACCOUNT=ed25519 PATH="$fakes:$PATH" \
    scripts/release-appcast.sh "$root/Hubloo-1.0.0.dmg" 1.0.0 "$root/notes.md" "$root/bucket.xml" >/dev/null
  ! grep -q fullReleaseNotesLink "$root/bucket.xml" || die "a feed of a bucket links to GitHub"
  grep -q 'url="https://updates.example.test/Hubloo-1.0.0.dmg"' "$root/bucket.xml" || die "the feed names another URL"
  grep -q 'sparkle:edSignature="' "$root/bucket.xml" || die "the disk image is not signed"
  grep -q '^edSignature: ' "$root/bucket.xml" || die "the feed is not signed"
}

test_make_takes_dry_run_as_a_switch() {
  cp "$scripts/../Makefile" "$repo/"
  git -C "$repo" add Makefile
  git -C "$repo" -c user.name=test -c user.email=test@example.test commit -qm "chore(tooling): make"
  local value
  for value in "" 0 1 true yes; do
    output="$(cd "$repo" && PATH="$fakes:$PATH" "$real_make" -n publish VERSION=1.2.3 DRY_RUN="$value" 2>&1)" &&
      status=0 || status=$?
    case "$value" in
      1 | true) expect_output "scripts/release-publish.sh --dry-run" ;;
      yes)
        expect_status 2
        expect_output "DRY_RUN is 1, true, 0 or nothing, not 'yes'"
        ;;
      *)
        expect_output "scripts/release-publish.sh"
        ! grep -q -- --dry-run <<<"$output" || die "DRY_RUN='$value' is a dry run"
        ;;
    esac
  done
  [[ ! -s "$FAKE_LOG" ]] || die "make -n ran the publication: $(cat "$FAKE_LOG")"
}

test_refuses_an_archive_that_is_not_the_service_of_the_app() {
  export FAKE_ARCHIVE_DIFFERS=1
  publish 1.2.3
  expect_refused "the hubloo of dist/hubloo-service-1.2.3.zip is not the one the app embeds"
}

test_refuses_an_archive_holding_more_than_the_service() {
  export FAKE_ARCHIVE_EXTRA=1
  publish 1.2.3
  expect_refused "dist/hubloo-service-1.2.3.zip holds something else than hubloo and hubloo-runner"
}

test_refuses_a_service_reading_another_feed() {
  export FAKE_SERVICE_FEED_URL=https://elsewhere.example.test/service-appcast.xml
  publish 1.2.3
  expect_refused "the service does not read its updates from https://updates.example.test/service-appcast.xml"
}

test_refuses_a_service_requiring_another_team() {
  export FAKE_COMPILED_TEAM=OTHER00000
  publish 1.2.3
  expect_refused "the service does not require the team EXAMPLE000 that signs it of the code of an update"
}

test_refuses_a_build_without_an_archive() {
  export FAKE_NO_ARCHIVE=1
  publish --dry-run 1.2.3
  expect_refused "no archive of the service dist/hubloo-service-1.2.3.zip: make dmg VERSION=1.2.3 builds it"
}

test_refuses_an_archive_already_in_the_bucket() {
  printf 'earlier' >"$FAKE_BUCKET/hubloo-service-1.2.3.zip"
  publish 1.2.3
  expect_refused "hubloo-service-1.2.3.zip is in the bucket already"
  expect_not_built
}

test_refuses_to_replace_an_archive_with_other_bytes() {
  publish --dry-run 1.2.3
  expect_status 0
  printf 'other bytes' >"$FAKE_BUCKET/hubloo-service-1.2.3.zip"
  publish --no-build 1.2.3
  expect_refused "hubloo-service-1.2.3.zip in the bucket differs from dist/hubloo-service-1.2.3.zip"
}

# settings name=value…: what scripts/release-service-settings.sh prints with these variables.
settings() {
  (cd "$repo" && env "$@" PATH="$fakes:$PATH" scripts/release-service-settings.sh 2>&1)
}

test_service_settings_come_from_the_environment_then_the_build_settings() {
  unset SPARKLE_FEED_URL SPARKLE_PUBLIC_ED_KEY DEVELOPMENT_TEAM SERVICE_FEED_URL
  export FAKE_SETTINGS="$root/settings-$RANDOM"
  cat >"$FAKE_SETTINGS" <<EOF
Build settings for action build and target Hubloo:
    DEVELOPMENT_TEAM = ABCDE12345
    SPARKLE_FEED_URL = https://updates.example.test/hubloo/appcast.xml
    SPARKLE_PUBLIC_ED_KEY = $PUBLIC
EOF
  output="$(settings)"
  [[ "$output" == "SERVICE_FEED_URL=https://updates.example.test/hubloo/service-appcast.xml SPARKLE_PUBLIC_ED_KEY=$PUBLIC DEVELOPMENT_TEAM=ABCDE12345" ]] ||
    die "read from the build settings: $output"
  output="$(settings SPARKLE_FEED_URL=https://other.example.test/appcast.xml DEVELOPMENT_TEAM=ZYXWV98765)"
  [[ "$output" == "SERVICE_FEED_URL=https://other.example.test/service-appcast.xml SPARKLE_PUBLIC_ED_KEY=$PUBLIC DEVELOPMENT_TEAM=ZYXWV98765" ]] ||
    die "the environment does not win: $output"
  output="$(settings SERVICE_FEED_URL=https://feeds.example.test/hubloo.xml)"
  [[ "$output" == "SERVICE_FEED_URL=https://feeds.example.test/hubloo.xml "* ]] || die "SERVICE_FEED_URL does not win: $output"
  export FAKE_SETTINGS=/dev/null
  output="$(settings)"
  [[ -z "$output" ]] || die "a build without settings got some: $output"
  local bad
  for bad in "DEVELOPMENT_TEAM=abcde 1234" "SPARKLE_PUBLIC_ED_KEY=not-a-key" "SERVICE_FEED_URL=http://updates.example.test/x.xml" \
    "SPARKLE_FEED_URL=https://updates.example.test/a b/appcast.xml"; do
    if output="$(settings "$bad")"; then
      die "took $bad: $output"
    fi
  done
}

# service_app: a release app whose helpers are a service and a runner.
service_app() {
  app="$(mktemp -d "$root/app-XXXXXX")/Hubloo.app"
  mkdir -p "$app/Contents/Helpers"
  printf 'the service' >"$app/Contents/Helpers/hubloo"
  printf 'the runner' >"$app/Contents/Helpers/hubloo-runner"
}

# package name=value…: runs scripts/release-service.sh on the app with these variables.
package() {
  output="$(cd "$repo" && env "$@" PATH="$fakes:$PATH" scripts/release-service.sh "$app" "$app/../dist/hubloo-service-1.2.3.zip" 2>&1)" &&
    status=0 || status=$?
}

test_service_archive_holds_the_binaries_of_the_app_alone() {
  service_app
  package
  expect_status 0
  local archive="$app/../dist/hubloo-service-1.2.3.zip"
  [[ "$(zipinfo -1 "$archive" | sort | paste -s -d ' ' -)" == "hubloo hubloo-runner" ]] ||
    die "the archive holds $(zipinfo -1 "$archive")"
  mkdir "$app/../unpacked"
  ditto -x -k "$archive" "$app/../unpacked"
  cmp -s "$app/../unpacked/hubloo" "$app/Contents/Helpers/hubloo" || die "the service differs"
  cmp -s "$app/../unpacked/hubloo-runner" "$app/Contents/Helpers/hubloo-runner" || die "the runner differs"
}

test_service_archive_refuses_binaries_the_release_would_not_ship() {
  service_app
  local refusal
  for refusal in "FAKE_SIGNATURE=broken|the signature of hubloo is broken" \
    "FAKE_IDENTIFIER=com.example.other|hubloo is signed as 'com.example.other', not com.hubloo.service" \
    "FAKE_ARCHS=x86_64|hubloo is not built for arm64" \
    "FAKE_NO_JIT=1|the runner lacks the allow-jit entitlement"; do
    package "${refusal%%|*}"
    expect_status 1
    expect_output "${refusal#*|}"
  done
  rm "$app/Contents/Helpers/hubloo-runner"
  package
  expect_status 1
  expect_output "hubloo-runner is missing"
}

tests=("$@")
if ((${#tests[@]} == 0)); then
  while read -r _ _ name; do
    if [[ "$name" == test_* ]]; then
      tests+=("$name")
    fi
  done < <(declare -F)
fi
# The tests run side by side, eight at a time: each waits mostly on swift.
run() {
  if (setup "$1" && "$1") >"$root/$1.out" 2>&1; then
    echo ok >"$root/$1.status"
  else
    echo FAIL >"$root/$1.status"
  fi
}
for ((i = 0; i < ${#tests[@]}; i += 8)); do
  for name in "${tests[@]:i:8}"; do
    run "$name" &
  done
  wait
done
failures=0
for name in "${tests[@]}"; do
  if [[ "$(cat "$root/$name.status")" == ok ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    sed 's/^/    /' "$root/$name.out"
    failures=$((failures + 1))
  fi
done
echo "${#tests[@]} tests, $failures failed"
((failures == 0))
