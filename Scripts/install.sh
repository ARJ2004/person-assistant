#!/bin/bash
# Builds Person Assistant from this folder and puts it in Applications. Run it again to update.
set -euo pipefail
cd "$(dirname "$0")/.."
stop() { echo "$1" >&2; exit 1; }

[ "$(uname -m)" = arm64 ] || stop "Person Assistant needs a Mac with Apple silicon."
version=$(sw_vers -productVersion)
[ "$(printf '%s\n' 14.4 "$version" | sort -V | head -1)" = 14.4 ] || stop "Person Assistant needs macOS 14.4 or later. This Mac has $version."
command -v swift >/dev/null && swift --version >/dev/null 2>&1 || stop "Swift is missing. Install Xcode 16.3 or later from the App Store, open it once, then run this again."
swift=$(swift --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+\.[0-9]+).*/\1/p' | head -1)
[ "$(printf '%s\n' 6.1 "$swift" | sort -V | head -1)" = 6.1 ] || stop "This needs Swift 6.1, which comes with Xcode 16.3. This Mac has Swift $swift."
pgrep -xq PersonAssistant && stop "Person Assistant is open. Quit it first, then run this again."

folder=/Applications
[ -w "$folder" ] || { folder="$HOME/Applications"; mkdir -p "$folder"; }
echo "Building. The first time takes a few minutes."
Scripts/build-app.sh release
# The new app is in place before the old one goes, so a full disk leaves the old one working.
ditto "dist/Person Assistant.app" "$folder/Person Assistant.app.new"
rm -rf "$folder/Person Assistant.app"
mv "$folder/Person Assistant.app.new" "$folder/Person Assistant.app"
echo "Installed in $folder. Your saved requests and settings were not touched."
open "$folder/Person Assistant.app"
