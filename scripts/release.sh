#!/bin/bash
# Builds an ad-hoc signed Proxima.app and packages it for distribution:
#   build/release/Proxima-<version>.dmg   (drag-to-Applications installer)
#   build/release/Proxima-<version>.zip   (used by the Homebrew cask)
# Usage: scripts/release.sh 1.1.0
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="${1:?usage: scripts/release.sh <version>}"

VERSION="$VERSION" SIGN_IDENTITY="-" bash scripts/build-app.sh

OUT="$ROOT/build/release"
rm -rf "$OUT"; mkdir -p "$OUT"
APP="$ROOT/build/Proxima.app"

echo "▶︎ Zip…"
ditto -c -k --keepParent "$APP" "$OUT/Proxima-$VERSION.zip"

echo "▶︎ DMG…"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/Proxima.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/READ ME FIRST.txt" <<TXT
1. Drag Proxima to Applications.
2. Proxima is not notarized by Apple, so macOS blocks the first launch.
   Open Terminal and run:  xattr -dr com.apple.quarantine /Applications/Proxima.app
   (or right-click Proxima > Open, then Open Anyway in System Settings > Privacy & Security).
Easier: install with Homebrew instead:  brew install --cask jonathalimax/tap/proxima
TXT
hdiutil create -volname "Proxima $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/Proxima-$VERSION.dmg" >/dev/null
rm -rf "$STAGE"

( cd "$OUT" && shasum -a 256 Proxima-$VERSION.* )
echo "✓ Release files in $OUT"
