#!/bin/bash
# Tests scripts/make-appcast.py: builds an appcast from a fake zip, adds a beta, and validates the XML.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
gen() { python3 -I scripts/make-appcast.py --notes-url "https://example.com/n" --signature "c2ln" --length 3 "$@"; }

echo fake > "$T/DBGram-2.0.0.zip"
gen --output "$T/a1.xml" --tag v2.0.0 --build 10 --url "https://example.com/DBGram-2.0.0.zip" --date "Mon, 01 Jan 2029 00:00:00 +0000"
gen --output "$T/a2.xml" --previous "$T/a1.xml" --tag v2.1.0-beta.1 --build 11 --url "https://example.com/DBGram-2.1.0-beta.1.zip"
# Same build again replaces the item; a corrupt previous appcast is ignored.
gen --output "$T/a3.xml" --previous "$T/a2.xml" --tag v2.1.0-beta.1 --build 11 --url "https://example.com/DBGram-2.1.0-beta.1.zip"
echo "<broken" > "$T/bad.xml"
gen --output "$T/a4.xml" --previous "$T/bad.xml" --tag v2.0.0 --build 10 --url "https://example.com/x.zip" 2>/dev/null

for f in a1 a2 a3 a4; do xmllint --noout "$T/$f.xml"; done
count() { xmllint --xpath "count($2)" "$T/$1.xml"; }
[[ $(count a1 "//item") == 1 ]] || fail "a1 should have 1 item"
[[ $(count a1 "//*[local-name()='channel' and namespace-uri()!='']") == 0 ]] || fail "stable item must have no sparkle:channel"
[[ $(count a2 "//item") == 2 ]] || fail "a2 should have 2 items"
[[ $(count a3 "//item") == 2 ]] || fail "a3 should still have 2 items"
[[ $(count a4 "//item") == 1 ]] || fail "a4 should have 1 item"
[[ $(xmllint --xpath "string(//item[1]/*[local-name()='version'])" "$T/a3.xml") == 11 ]] || fail "newest item must be first"
[[ $(xmllint --xpath "string(//item[1]/*[local-name()='channel'])" "$T/a3.xml") == beta ]] || fail "pre-release needs channel beta"
[[ $(xmllint --xpath "string(//item[2]/*[local-name()='shortVersionString'])" "$T/a3.xml") == 2.0.0 ]] || fail "short version"
[[ $(xmllint --xpath "string(//item[1]/enclosure/@*[local-name()='edSignature'])" "$T/a3.xml") == c2ln ]] || fail "edSignature"
[[ $(xmllint --xpath "string(//item[1]/*[local-name()='minimumSystemVersion'])" "$T/a3.xml") == 14.0 ]] || fail "minimumSystemVersion"
gen --output "$T/a5.xml" --tag v0.3.0 --build 1 --url "https://example.com/z.zip"
[[ $(xmllint --xpath "string(//item/*[local-name()='channel'])" "$T/a5.xml") == beta ]] || fail "v0.* is a pre-release"
echo "appcast tests passed"
