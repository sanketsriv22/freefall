#!/usr/bin/env bash
# Build Freefall.app from the Swift package.
#   scripts/bundle.sh                 release build, ad-hoc signed
#   SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh
#                                     sign with a real identity so macOS keeps your
#                                     permission grants across rebuilds
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
IDENTITY="${SIGN_IDENTITY:--}"
APP="build/Freefall.app"

swift build -c "$CONFIG" --product Freefall
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Freefall"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Freefall"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --sign "$IDENTITY" --identifier local.freefall.Freefall "$APP"
codesign --verify --verbose=1 "$APP"

echo "Built $APP"
echo "Run it with:  open $APP"
