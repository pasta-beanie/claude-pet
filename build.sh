#!/bin/sh
# Builds ClaudePet.app next to this script.
set -e
cd "$(dirname "$0")"
mkdir -p ClaudePet.app/Contents/MacOS
swiftc -O -swift-version 5 ClaudePet.swift -o ClaudePet.app/Contents/MacOS/ClaudePet
cat > ClaudePet.app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Claude Pet</string>
<key>CFBundleIdentifier</key><string>local.claude-pet</string>
<key>CFBundleExecutable</key><string>ClaudePet</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign -s - --force ClaudePet.app >/dev/null 2>&1 || true
echo "built ClaudePet.app"
