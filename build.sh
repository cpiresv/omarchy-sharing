#!/bin/bash
# Builds, signs and installs Omarchy Sharing, then restarts it.
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -f config.json ]]; then
    echo "Copy config.example.json to config.json and fill it in first." >&2
    exit 1
fi
label=local.omarchy-sharing.switch
agent="$HOME/Library/LaunchAgents/$label.plist"
installed="$HOME/Applications/Omarchy Sharing.app"
# Signing the installed copy in place makes macOS kill the running app, so a finished copy replaces it.
work=$(mktemp -d)
app="$work/Omarchy Sharing.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O OmarchySharing.swift ResourceMonitor.swift -o "$app/Contents/MacOS/OmarchySharing"
cp Info.plist "$app/Contents/Info.plist"
cp mac-sharing.sh resource-stats.py config.json "$app/Contents/Resources/"
# The logo is a trademark and is not in the repository. Without it the menu bar shows an "O".
[[ ! -f omarchy-logo.svg ]] || cp omarchy-logo.svg "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
[[ ! -e "$installed" ]] || mv "$installed" "$work/previous.app"
mv "$app" "$installed"
if ! launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
    [[ -f "$agent" ]] || sed "s|__HOME__|$HOME|" LaunchAgent.plist > "$agent"
    launchctl bootstrap "gui/$(id -u)" "$agent"
fi
launchctl kickstart -k "gui/$(id -u)/$label"
rm -rf "$work"
