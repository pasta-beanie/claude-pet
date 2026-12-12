#!/bin/sh
# Starts Claude Pet at login (~/Library/LaunchAgents/local.claude-pet.plist).
#   ./login.sh           start at login, and start now
#   ./login.sh --remove  stop starting at login (a running pet keeps running)
# It is restarted if it crashes, but stays closed when you quit it from its menu.
set -e
cd "$(dirname "$0")"
PLIST="$HOME/Library/LaunchAgents/local.claude-pet.plist"
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
if [ "$1" = "--remove" ]; then
    rm -f "$PLIST"
    echo "Claude Pet will no longer start at login"
    exit 0
fi
[ -x ClaudePet.app/Contents/MacOS/ClaudePet ] || ./build.sh
pkill -f ClaudePet.app/Contents/MacOS/ClaudePet || true
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>local.claude-pet</string>
<key>ProgramArguments</key><array><string>$(pwd)/ClaudePet.app/Contents/MacOS/ClaudePet</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ProcessType</key><string>Interactive</string>
<key>StandardErrorPath</key><string>$HOME/Library/Logs/claude-pet.log</string>
</dict></plist>
EOF
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Claude Pet now starts at login (and is running). Run ./login.sh again if you move this folder."
