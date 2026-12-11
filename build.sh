#!/bin/sh
# Builds "Palmpad.app" into the build folder.
set -e
cd "$(dirname "$0")"
APP="build/Palmpad.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 Sources/*.swift -o "$APP/Contents/MacOS/Palmpad"
cp web/index.html web/THIRD-PARTY.txt "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.phoneremote</string>
  <key>CFBundleName</key><string>Palmpad</string>
  <key>CFBundleExecutable</key><string>Palmpad</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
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
