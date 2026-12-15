#!/bin/bash
# Builds Proxima.app into ./build/Proxima.app
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP="$ROOT/build/Proxima.app"
VERSION="${VERSION:-1.1.0}"

echo "▶︎ Building release binary…"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Proxima"

echo "▶︎ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Proxima"
cp "$(dirname "$BIN")/proxima-mcp" "$APP/Contents/MacOS/proxima-mcp"   # stdio MCP bridge for AI clients

echo "▶︎ Generating icon…"
TMP="$(mktemp -d)"
ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
swift scripts/make-icon.swift "$TMP/icon1024.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$TMP"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>Proxima</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>com.jonathalimax.proxima</string>
  <key>CFBundleName</key><string>Proxima</string>
  <key>CFBundleDisplayName</key><string>Proxima</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><false/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key><string>Proxima listens on your local network so physical devices can route traffic through it.</string>
</dict>
</plist>
PLIST

# SIGN_IDENTITY="-" forces ad-hoc signing (used for public releases; a personal dev cert is useless on other Macs).
if [ -n "${SIGN_IDENTITY:-}" ]; then
  IDENTITY="$([ "$SIGN_IDENTITY" = "-" ] || echo "$SIGN_IDENTITY")"
else
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development" | head -1 | sed -E 's/.*"(.*)".*/\1/' || true)"
fi
if [ -n "${IDENTITY:-}" ]; then
  echo "▶︎ Signing with: $IDENTITY"
  codesign --force --deep --sign "$IDENTITY" "$APP"
else
  echo "▶︎ Ad-hoc signing"
  codesign --force --deep --sign - "$APP"
fi

echo "✓ Built $APP"
echo "  Run: open \"$APP\""
