#!/bin/sh
# Builds "Palmpad.app" into the build folder.
set -e
cd "$(dirname "$0")"
APP="build/Palmpad.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/*.swift -o "$APP/Contents/MacOS/Palmpad"
cp web/index.html web/THIRD-PARTY.txt docs/figtree.woff2 assets/AppIcon.icns "$APP/Contents/Resources/"
# The helper for VS Code, packed the way VS Code installs extensions.
VERSION=$(plutil -extract version raw vscode/extension/package.json)
rm -rf build/helper
cp -R vscode build/helper
sed -i '' "s/@VERSION@/$VERSION/" build/helper/extension.vsixmanifest
(cd build/helper && zip -qrX "../Palmpad.app/Contents/Resources/palmpad-$VERSION.vsix" . -x '.*')
rm -rf build/helper
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.phoneremote</string>
  <key>CFBundleName</key><string>Palmpad</string>
  <key>CFBundleExecutable</key><string>Palmpad</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>1.4.2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Shows your open Chrome tabs on your phone, and turns dark mode on or off from it.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Lets you turn Bluetooth on or off from your phone.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Lets your iPhone connect to this Mac as a remote.</string>
</dict>
</plist>
PLIST
# Signing with the same certificate each time lets macOS keep the app's permissions
# across updates. Without that certificate the app is signed anonymously.
SIGN="-"
security find-certificate -c "Phone Remote Signing" >/dev/null 2>&1 && SIGN="Phone Remote Signing"
codesign --force --sign "$SIGN" "$APP"
echo "Built $APP"
