#!/bin/bash
# Tests the update path end to end on this Mac, with no GitHub involved:
#   1. builds "old" (1.0.0, build 1) and "new" (1.0.1, build 2) apps signed with a THROWAWAY key pair,
#   2. serves an appcast and the new zip from a local web server,
#   3. starts the old app pointed at it (DBGRAM_FEED_URL, honoured only by development builds, DEV_BUILD=1),
#      with automatic download and install switched on for that run only,
#   4. waits for the update to be downloaded and installed, and checks the old app is now 1.0.1.
# Everything lives in a temp directory; the real key (sparkle/public-ed-key.txt) is not touched.
# The test apps use their own bundle identifier (dev.n1klion.dbgram.updatetest), so they do not mix with your
# DBGram settings; the script deletes that preferences domain afterwards.
#
# Usage: scripts/test-update.sh [--keep]    (--keep leaves the temp directory in place)
# Manual variant: see "Testing updates" in AGENTS.md.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

KEEP=0; [[ "${1:-}" == "--keep" ]] && KEEP=1
PORT="${PORT:-8765}"
DOMAIN=dev.n1klion.dbgram.updatetest
T="$(mktemp -d)"
SERVER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && { kill "$SERVER_PID" && wait "$SERVER_PID"; } 2>/dev/null || true
  osascript -e "tell application id \"$DOMAIN\" to quit" >/dev/null 2>&1 || true
  defaults delete "$DOMAIN" >/dev/null 2>&1 || true
  if [[ $KEEP == 1 ]]; then echo "kept $T"; else rm -rf "$T"; fi
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

BIN="$(scripts/sparkle-tools.sh)"
swift scripts/gen-test-key.swift "$T/private-key.txt" > "$T/public-key.txt"

export BUNDLE_ID="$DOMAIN" DEV_BUILD=1 SPARKLE_PUBLIC_KEY_FILE="$T/public-key.txt" SU_FEED_URL="http://127.0.0.1:$PORT/appcast.xml"
mkdir -p "$T/old" "$T/serve"

echo "== Building old (1.0.0, build 1)"
VERSION=1.0.0 BUILD_NUMBER=1 scripts/build-app.sh >/dev/null
ditto build/DBGram.app "$T/old/DBGram.app"

echo "== Building new (1.0.1, build 2)"
VERSION=1.0.1 BUILD_NUMBER=2 scripts/build-app.sh >/dev/null
ditto -c -k --keepParent build/DBGram.app "$T/serve/DBGram-1.0.1.zip"

SIGNATURE="$("$BIN/sign_update" --ed-key-file "$T/private-key.txt" -p "$T/serve/DBGram-1.0.1.zip")"
python3 -I scripts/make-appcast.py --output "$T/serve/appcast.xml" --tag v1.0.1 --build 2 \
  --url "http://127.0.0.1:$PORT/DBGram-1.0.1.zip" --notes-url "http://127.0.0.1:$PORT/notes.html" \
  --signature "$SIGNATURE" --length "$(stat -f%z "$T/serve/DBGram-1.0.1.zip")"
echo "<p>Test release</p>" > "$T/serve/notes.html"

echo "== Serving $T/serve on port $PORT"
(cd "$T/serve" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >"$T/server.log" 2>&1) &
SERVER_PID=$!
sleep 1

version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$T/old/DBGram.app/Contents/Info.plist"; }
[[ "$(version)" == 1.0.0 ]] || fail "old app should start at 1.0.0"

echo "== Starting the old app; it should find, download and install 1.0.1"
# Command-line arguments land in the app's defaults for this run only (nothing is written for them).
env DBGRAM_FEED_URL="http://127.0.0.1:$PORT/appcast.xml" "$T/old/DBGram.app/Contents/MacOS/DBGram" \
  -SUEnableAutomaticChecks YES -SUAutomaticallyUpdate YES -SUScheduledCheckInterval 60 \
  -SUSendProfileInfo NO >"$T/app.log" 2>&1 &
APP_PID=$!

for _ in $(seq 1 90); do
  grep -q "DBGram-1.0.1.zip" "$T/server.log" 2>/dev/null && break
  sleep 1
done
grep -q "appcast.xml" "$T/server.log" || fail "the app never fetched the appcast (see $T/app.log, $T/server.log; use --keep)"
grep -q "DBGram-1.0.1.zip" "$T/server.log" || fail "the app fetched the appcast but did not download the update"
echo "   downloaded; quitting the app so Sparkle can install it"
sleep 3
osascript -e "tell application id \"$DOMAIN\" to quit" >/dev/null 2>&1 || kill "$APP_PID" 2>/dev/null || true

for _ in $(seq 1 30); do
  [[ "$(version)" == 1.0.1 ]] && break
  sleep 1
done
[[ "$(version)" == 1.0.1 ]] || fail "the old app is still $(version) after the update"
codesign --verify --deep --strict "$T/old/DBGram.app" || fail "the updated app's signature is broken"
echo "PASS: 1.0.0 updated itself to $(version)"
