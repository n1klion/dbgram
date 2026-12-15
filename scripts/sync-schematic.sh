#!/usr/bin/env bash
# Re-vendor the schematic spec and examples, re-extract the doc code blocks and regenerate the golden
# files that Tests/SchmKitTests/ConformanceTests.swift compares SchmKit against.
#
#   scripts/sync-schematic.sh [<commit-or-path>]
#
# The schematic checkout is the argument, $SCHEMATIC_DIR, or ../schematic. If the argument is not a
# directory it is taken as a commit of that checkout. Needs cargo and jq. Writes SCHEMATIC_VERSION.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIX="$ROOT/Tests/SchmKitTests/Fixtures"

for tool in cargo jq git awk; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: '$tool' is required but not installed" >&2; exit 1; }
done

ARG="${1:-}"
SRC="${SCHEMATIC_DIR:-$ROOT/../schematic}"
WORKTREE=""
cleanup() { [[ -n "$WORKTREE" ]] && git -C "$SRC" worktree remove --force "$WORKTREE" >/dev/null 2>&1 || true; }
trap cleanup EXIT

if [[ -n "$ARG" ]]; then
  if [[ -d "$ARG" ]]; then
    SRC="$ARG"
  else
    [[ -d "$SRC/.git" || -f "$SRC/.git" ]] || { echo "error: no schematic checkout at $SRC (set SCHEMATIC_DIR)" >&2; exit 1; }
    WORKTREE="$(mktemp -d)/schematic"
    git -C "$SRC" worktree add --detach "$WORKTREE" "$ARG" >/dev/null
    SRC="$WORKTREE"
  fi
fi
[[ -d "$SRC/spec/examples" ]] || { echo "error: $SRC is not a schematic checkout (no spec/examples)" >&2; exit 1; }
SRC="$(cd "$SRC" && pwd)"

echo "Building schematic CLI in $SRC"
( cd "$SRC" && cargo build -q -p schematic-cli )
BIN="$SRC/target/debug/schematic"
[[ -x "$BIN" ]] || { echo "error: $BIN was not built" >&2; exit 1; }

mkdir -p "$FIX/schematic" "$FIX/docs" "$FIX/broken" "$FIX/golden"

# 1. Vendored copies.
rm -f "$FIX"/schematic/*
cp "$SRC"/spec/examples/*.schm "$FIX/schematic/"
cp "$SRC/spec/language.md" "$SRC/docs/writing-schemas.md" "$FIX/schematic/"

# 2. Doc blocks: every ```schm fence, numbered per document.
rm -f "$FIX"/docs/*
for md in language writing-schemas; do
  awk -v dir="$FIX/docs" -v base="$md" '
    /^```schm[[:space:]]*$/ { inblock = 1; n++; out = sprintf("%s/%s-%02d.schm", dir, base, n); printf "" > out; next }
    /^```/ && inblock { inblock = 0; close(out); next }
    inblock { print > out }
  ' "$FIX/schematic/$md.md"
done

# 3. Goldens. check runs from the fixture's directory so that "file" is just the file name.
rm -rf "$FIX/golden"
for dir in schematic docs broken; do
  mkdir -p "$FIX/golden/$dir"
  for f in "$FIX/$dir"/*.schm; do
    [[ -e "$f" ]] || continue
    name="$(basename "$f" .schm)"
    "$BIN" model "$f" | jq -S . > "$FIX/golden/$dir/$name.model.json"
    # check exits 1 when the file has errors; that is expected here.
    ( cd "$FIX/$dir" && "$BIN" check "$name.schm" --json | jq -S . > "$FIX/golden/$dir/$name.check.json" ) || true
  done
done

# 4. Version.
git -C "$SRC" rev-parse HEAD > "$ROOT/SCHEMATIC_VERSION"

echo "Pinned schematic $(cat "$ROOT/SCHEMATIC_VERSION")"
echo "Fixtures: $(ls "$FIX"/schematic/*.schm | wc -l | tr -d ' ') examples, $(ls "$FIX"/docs | wc -l | tr -d ' ') doc blocks, $(ls "$FIX"/broken | wc -l | tr -d ' ') broken"
cd "$ROOT"
git add -N SCHEMATIC_VERSION Tests/SchmKitTests/Fixtures 2>/dev/null || true
git diff --stat -- SCHEMATIC_VERSION Tests/SchmKitTests/Fixtures
