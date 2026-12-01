#!/bin/zsh
set -e
cd "$(dirname "$0")"
APP=NotchLock.app
mkdir -p $APP/Contents/MacOS
# -target: without it swiftc uses the build machine's OS as minimum and the app won't launch on older macOS
swiftc -O -swift-version 5 -target arm64-apple-macos14 -o $APP/Contents/MacOS/NotchLock main.swift
cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.notchlock</string>
  <key>CFBundleName</key><string>NotchLock</string>
  <key>CFBundleExecutable</key><string>NotchLock</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
EOF
# A stable signing identity keeps the Accessibility grant across rebuilds; ad-hoc changes it on every build.
ID=${SIGN_ID:-"NotchLock Dev"}
if security find-identity -p codesigning | grep -q "\"$ID\""; then
  codesign --force --options runtime -s "$ID" $APP
else
  codesign --force --options runtime -s - $APP
  echo "Hinweis: ad-hoc signiert – nach jedem Build Bedienungshilfen neu erlauben:"
  echo "  tccutil reset Accessibility local.notchlock"
  echo "  Dauerhaft: Schlüsselbundverwaltung → Zertifikatsassistent → Zertifikat erstellen,"
  echo "  Name \"$ID\", Typ \"Codesignatur\". Danach neu bauen."
fi
$APP/Contents/MacOS/NotchLock --selftest
echo "Fertig: open $PWD/$APP"
