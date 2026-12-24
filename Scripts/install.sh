#!/bin/bash
# Builds Person Assistant from this folder and puts it in Applications. Run it again to update.
# With --no-open the app isn't opened at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
stop() { echo "$1" >&2; exit 1; }
opens=yes
case "${1:-}" in
  "") ;;
  --no-open) opens=no ;;
  *) stop "usage: Scripts/install.sh [--no-open]" ;;
esac
# True when the second version is the same as the first or later.
reaches() { [ "$(printf '%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]; }

[ "$(uname -m)" = arm64 ] || stop "Person Assistant needs a Mac with Apple silicon."
version=$(sw_vers -productVersion)
reaches 14.4 "$version" || stop "Person Assistant needs macOS 14.4 or later. This Mac has $version."
swift=$(swift --version 2>/dev/null | sed -nE 's/.*Swift version ([0-9]+\.[0-9]+).*/\1/p' | head -1) || true
[ -n "$swift" ] || stop "Swift is missing. Run xcode-select --install, or install Xcode 16.3 or later and open it once. Then run this again."
reaches 6.1 "$swift" || stop "This needs Swift 6.1, which comes with Xcode 16.3 and the Command Line Tools of the same version. This Mac has Swift $swift. Update them in System Settings, General, Software Update."
is_open() { pgrep -xq PersonAssistant; }
is_open && stop "Person Assistant is open. Quit it first, then run this again."

folder=/Applications
[ -w "$folder" ] || { folder="$HOME/Applications"; mkdir -p "$folder"; }
new="$folder/Person Assistant.app.new"
# Half a copy is never left behind.
trap 'rm -rf "$new"' EXIT
echo "Building. The first time takes a few minutes."
Scripts/build-app.sh release
# Someone may have opened it during the build.
is_open && stop "Person Assistant is open. Quit it first, then run this again."
# The new app is whole and in place before the old one goes, so a full disk leaves the old one working.
rm -rf "$new"
ditto "dist/Person Assistant.app" "$new"
codesign --verify --strict "$new"
updates=no
[ -d "$folder/Person Assistant.app" ] && updates=yes
rm -rf "$folder/Person Assistant.app"
mv "$new" "$folder/Person Assistant.app"
# A second copy would show up in Spotlight, and opening that one confuses macOS's permissions.
rm -rf "dist/Person Assistant.app"
echo "Installed in $folder. Your saved requests and settings were not touched."
# Without a certificate each build is a new app to macOS. The old permission then still looks on, but gives silence.
# This clears it for this app alone, so macOS asks again.
if [ "$updates" = yes ] && [ -z "${CODESIGN_IDENTITY:-}" ]; then
  for service in Microphone AudioCapture; do tccutil reset "$service" io.github.arj2004.personassistant >/dev/null 2>&1 || true; done
  echo "macOS will ask for the microphone and the call's sound again at the next recording."
fi
if [ "$opens" = yes ]; then open "$folder/Person Assistant.app"; fi
