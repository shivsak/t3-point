#!/bin/sh
# Keeps T3 Point always on: starts it at login and restarts it after a crash.
# Quit from the menu keeps it off until the next login. Run: ./install-login-item.sh
# To undo: launchctl bootout gui/$(id -u)/dev.shiv.t3point && rm ~/Library/LaunchAgents/dev.shiv.t3point.plist
set -e
cd "$(dirname "$0")"
APP="${1:-$HOME/Applications/T3 Point.app}"
[ -d "$APP" ] || APP="/Applications/T3 Point.app"
[ -d "$APP" ] || { echo "T3 Point.app not found in ~/Applications or /Applications"; exit 1; }
PLIST="$HOME/Library/LaunchAgents/dev.shiv.t3point.plist"
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.t3point"
sed -e "s|__APP__|$APP|" -e "s|__HOME__|$HOME|" dev.shiv.t3point.plist > "$PLIST"
launchctl bootout "gui/$(id -u)/dev.shiv.t3point" 2>/dev/null || true
pkill -x T3Point 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "T3 Point will now start at login ($PLIST)"
