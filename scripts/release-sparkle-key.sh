#!/usr/bin/env bash
# Fails unless the private EdDSA key of the updates matches the public key the app is built with:
# with another key, the installed apps would refuse every update.
#
#   SPARKLE_ED_PRIVATE_KEY=… SPARKLE_PUBLIC_ED_KEY=… scripts/release-sparkle-key.sh
#
# The private key is the base64 seed generate_keys -x exports.
set -euo pipefail

: "${SPARKLE_ED_PRIVATE_KEY:?}" "${SPARKLE_PUBLIC_ED_KEY:?}"

public="$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | swift -e '
import CryptoKit
import Foundation

let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
guard let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
else {
  FileHandle.standardError.write(Data("SPARKLE_ED_PRIVATE_KEY is not the base64 seed of an EdDSA key\n".utf8))
  exit(1)
}
print(key.publicKey.rawRepresentation.base64EncodedString())
')"

if [[ "$public" != "$SPARKLE_PUBLIC_ED_KEY" ]]; then
  echo "error: SPARKLE_ED_PRIVATE_KEY does not match SPARKLE_PUBLIC_ED_KEY, whose public key is $public" >&2
  exit 1
fi
echo "the Sparkle keys match"
