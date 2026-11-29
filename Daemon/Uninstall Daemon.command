#!/bin/zsh
set -euo pipefail

label="local.luna-oxygen-bridge.daemon"
domain="gui/$UID"
plist_path="$HOME/Library/LaunchAgents/$label.plist"

if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
fi
rm -f "$plist_path"

echo "Persistent LUNA Oxygen Bridge stopped and removed."
echo
read -k 1 "?Press any key to close."
