#!/bin/bash
# Builds a release DBGram.app into ./build.
# Usage: scripts/build-app.sh [--universal] [--install]
#   --universal  Apple Silicon + Intel binary (used by CI)
#   --install    copy to /Applications, register .schm files, link the `dbgram` CLI into $CLI_DIR (/usr/local/bin)
#   VERSION=1.2.3 sets the app version (CI passes the git tag)
#   BUILD_NUMBER=42 sets CFBundleVersion, which Sparkle compares (CI passes the run number)
#   SU_FEED_URL=… overrides the appcast URL baked into Info.plist (scripts/test-update.sh)
#   DEV_BUILD=1 lets the app honour DBGRAM_FEED_URL (development builds only)
#   BUNDLE_ID=… overrides the bundle identifier (scripts/test-update.sh uses its own, to keep preferences apart)
#   SPARKLE_PUBLIC_KEY_FILE=… reads the public key from another file (scripts/test-update.sh)
#   sparkle/public-ed-key.txt holds the Sparkle EdDSA public key (scripts/sparkle-keys.sh); without it
#   the app is built with no updater keys and its updater stays off.
set -euo pipefail
cd "$(dirname "$0")/.."

UNIVERSAL=0
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --install) INSTALL=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done
VERSION="${VERSION:-1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SU_FEED_URL="${SU_FEED_URL:-https://github.com/n1klion/dbgram/releases/latest/download/appcast.xml}"
DEV_BUILD="${DEV_BUILD:-0}"
BUNDLE_ID="${BUNDLE_ID:-dev.n1klion.dbgram}"
KEY_FILE="${SPARKLE_PUBLIC_KEY_FILE:-sparkle/public-ed-key.txt}"

# Sparkle updater keys for Info.plist.
SPARKLE_PLIST=""
if [[ -s "$KEY_FILE" ]]; then
  SU_PUBLIC_KEY="$(tr -d '[:space:]' < "$KEY_FILE")"
  SPARKLE_PLIST="  <key>SUFeedURL</key><string>${SU_FEED_URL}</string>
  <key>SUPublicEDKey</key><string>${SU_PUBLIC_KEY}</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUScheduledCheckInterval</key><integer>86400</integer>"
else
  echo "warning: $KEY_FILE is missing (run scripts/sparkle-keys.sh): building without updater keys, the app will not update itself" >&2
fi
if [[ $DEV_BUILD == 1 ]]; then SPARKLE_PLIST="$SPARKLE_PLIST
  <key>DBGramDevBuild</key><true/>"; fi

ARCH_FLAGS=()
if [[ $UNIVERSAL == 1 ]]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi
swift build -c release --product DBGram ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)/DBGram"

APP=build/DBGram.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DBGram"
# `dbgram guide` prints this file
cp docs/writing-schemas.md "$APP/Contents/Resources/writing-schemas.md"

# Sparkle.framework (a SwiftPM binary artifact; the xcframework slice holds both architectures).
SPARKLE_FW="$(find .build/artifacts -type d -name Sparkle.framework -path '*macos-*' | head -n1)"
[[ -n "$SPARKLE_FW" ]] || { echo "Sparkle.framework not found in .build/artifacts" >&2; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
# The app is not sandboxed, so Sparkle's Installer and Downloader XPC services are not needed
# (https://sparkle-project.org/documentation/sandboxing/); the framework talks to Autoupdate directly.
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"
# SwiftPM links the binary against the build directory; point it at the bundled copy instead.
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/DBGram"

# Icon
TMP=$(mktemp -d)
swift scripts/make-icon.swift "$TMP/icon.png"
ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$TMP"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DBGram</string>
  <key>CFBundleDisplayName</key><string>DBGram</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleExecutable</key><string>DBGram</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
${SPARKLE_PLIST}
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>dev.n1klion.dbgram</string>
      <key>CFBundleURLSchemes</key><array><string>dbgram</string></array>
    </dict>
  </array>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>dev.n1klion.schm</string>
      <key>UTTypeDescription</key><string>Schematic Schema</string>
      <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
      <key>UTTypeTagSpecification</key>
      <dict><key>public.filename-extension</key><array><string>schm</string></array></dict>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Schematic Schema</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>LSItemContentTypes</key><array><string>dev.n1klion.schm</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Ad-hoc signing, inside out: Sparkle's helpers, then the framework, then the app.
# No --deep: Sparkle recommends signing each piece explicitly.
FW="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for code in "$FW/Autoupdate" "$FW/Updater.app" "$APP/Contents/Frameworks/Sparkle.framework" "$APP"; do
  codesign --force --sign - "$code" 2> >(grep -v "replacing existing signature" >&2)
done
echo "Built $APP"

if [[ $INSTALL == 1 ]]; then
  rm -rf /Applications/DBGram.app
  cp -R "$APP" /Applications/
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/DBGram.app
  echo "Installed to /Applications/DBGram.app"
  # Command-line entry point: `dbgram open|check|render|guide …` (see `dbgram help`).
  CLI_DIR="${CLI_DIR:-/usr/local/bin}"
  if [[ -d "$CLI_DIR" && -w "$CLI_DIR" ]]; then
    ln -sf /Applications/DBGram.app/Contents/MacOS/DBGram "$CLI_DIR/dbgram"
    echo "Linked $CLI_DIR/dbgram"
  else
    echo "To use the CLI: sudo ln -sf /Applications/DBGram.app/Contents/MacOS/DBGram $CLI_DIR/dbgram"
    echo "  (or set CLI_DIR to a writable directory on your PATH, e.g. CLI_DIR=~/.local/bin)"
  fi
fi
