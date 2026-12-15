#!/bin/bash
# Downloads Sparkle's command-line tools (sign_update, generate_keys, …) and prints the directory
# that holds them. The release tarball is pinned and verified by SHA-256.
# Usage: SPARKLE_BIN="$(scripts/sparkle-tools.sh)"   (progress goes to stderr)
# Keep SPARKLE_VERSION in step with the Sparkle version in Package.swift.
set -euo pipefail

SPARKLE_VERSION="2.11.0"
SPARKLE_SHA256="34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e"

CACHE="${SPARKLE_CACHE:-${TMPDIR:-/tmp}/dbgram-sparkle-$SPARKLE_VERSION}"
if [[ ! -x "$CACHE/bin/sign_update" ]]; then
  rm -rf "$CACHE"; mkdir -p "$CACHE/download"
  echo "Downloading Sparkle $SPARKLE_VERSION tools…" >&2
  curl -fsSL -o "$CACHE/download/Sparkle.tar.xz" \
    "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
  echo "$SPARKLE_SHA256  $CACHE/download/Sparkle.tar.xz" | shasum -a 256 -c - >&2
  tar -xf "$CACHE/download/Sparkle.tar.xz" -C "$CACHE" ./bin
  rm -rf "$CACHE/download"
fi
echo "$CACHE/bin"
