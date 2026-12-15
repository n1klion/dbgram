#!/bin/bash
# One-time setup of the Sparkle update signing key. Run it locally, as the maintainer.
#
#   scripts/sparkle-keys.sh            create the key if needed, write the public key file
#   scripts/sparkle-keys.sh --upload   also store the private key as the repository secret
#
# It runs Sparkle's `generate_keys`, which creates an EdDSA key pair and stores the PRIVATE key in your
# login Keychain (or reuses the one already there). Then it writes the PUBLIC key to
# sparkle/public-ed-key.txt (commit this file: build-app.sh puts it in Info.plist as SUPublicEDKey).
#
# With --upload it additionally exports the private key (`generate_keys -x`) into a temporary directory,
# pipes it into `gh secret set SPARKLE_PRIVATE_KEY` (the repo comes from the `origin` remote, falling back
# to n1klion/dbgram) and always deletes the directory. The private key is never printed.
# Every installed app trusts only this key. If you lose it, users must reinstall by hand, so keep a backup.
set -euo pipefail
cd "$(dirname "$0")/.."

UPLOAD=0
case "${1:-}" in
  "") ;;
  --upload) UPLOAD=1 ;;
  *) echo "usage: scripts/sparkle-keys.sh [--upload]" >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { echo "usage: scripts/sparkle-keys.sh [--upload]" >&2; exit 2; }

BIN="$(scripts/sparkle-tools.sh)"
"$BIN/generate_keys" >/dev/null   # creates the key on first run, otherwise no-op (may ask for Keychain access)
PUBLIC="$("$BIN/generate_keys" -p)"
[[ -n "$PUBLIC" ]] || { echo "could not read the public key" >&2; exit 1; }
mkdir -p sparkle
if [[ -f sparkle/public-ed-key.txt && "$(cat sparkle/public-ed-key.txt)" == "$PUBLIC" ]]; then
  echo "Public key already up to date in sparkle/public-ed-key.txt: $PUBLIC"
else
  echo "$PUBLIC" > sparkle/public-ed-key.txt
  echo "Public key written to sparkle/public-ed-key.txt: $PUBLIC"
fi

if [[ $UPLOAD -eq 0 ]]; then
  echo
  echo "Next, run \`scripts/sparkle-keys.sh --upload\` to store the private key as the repository secret."
  echo "Then commit sparkle/public-ed-key.txt before the next release."
  exit 0
fi

REPO="$(git remote get-url origin 2>/dev/null | sed -E 's#^.*github\.com[:/]##; s#\.git$##' || true)"
[[ "$REPO" =~ ^[^/]+/[^/]+$ ]] || REPO="n1klion/dbgram"

DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
# generate_keys -x refuses to overwrite, so export to a fresh path inside the new directory.
"$BIN/generate_keys" -x "$DIR/key" >/dev/null
gh secret set SPARKLE_PRIVATE_KEY -R "$REPO" < "$DIR/key"
echo "Stored SPARKLE_PRIVATE_KEY in $REPO."
echo "Commit sparkle/public-ed-key.txt before the next release."
