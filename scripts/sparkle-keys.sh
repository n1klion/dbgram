#!/bin/bash
# One-time setup of the Sparkle update signing key. Run it locally, as the maintainer.
#
#   scripts/sparkle-keys.sh
#
# It runs Sparkle's `generate_keys`, which creates an EdDSA key pair and stores the PRIVATE key in your
# login Keychain (or reuses the one already there). Then it:
#   1. writes the PUBLIC key to sparkle/public-ed-key.txt (commit this file: build-app.sh puts it in
#      Info.plist as SUPublicEDKey);
#   2. prints the `gh secret set SPARKLE_PRIVATE_KEY` command (exporting the private key with
#      `generate_keys -x`) that stores it as the repository secret the release workflow signs with.
#      The script never exports or prints the private key itself.
# Every installed app trusts only this key. If you lose it, users must reinstall by hand, so keep a backup.
set -euo pipefail
cd "$(dirname "$0")/.."

BIN="$(scripts/sparkle-tools.sh)"
"$BIN/generate_keys" >/dev/null   # creates the key on first run, otherwise no-op (may ask for Keychain access)
PUBLIC="$("$BIN/generate_keys" -p)"
[[ -n "$PUBLIC" ]] || { echo "could not read the public key" >&2; exit 1; }
mkdir -p sparkle
echo "$PUBLIC" > sparkle/public-ed-key.txt
echo "Public key written to sparkle/public-ed-key.txt: $PUBLIC"

cat <<MSG

Next, store the private key as the repository secret (the file is deleted right after):

  KEY="\$(mktemp)" && "$BIN/generate_keys" -x "\$KEY" && gh secret set SPARKLE_PRIVATE_KEY < "\$KEY"; rm -f "\$KEY"

Then commit sparkle/public-ed-key.txt before the next release.
MSG
