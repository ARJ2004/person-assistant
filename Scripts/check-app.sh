#!/bin/bash
# Checks a finished app the way another Mac would meet it: its signature, what it says about itself, what it needs,
# and that it opens and shows its screens on made-up data. Move .build away first, or a file that's missing from
# the app would be found there.
# usage: check-app.sh <path of the app> <empty folder>
set -euo pipefail
app=$1 work=$2
program="$app/Contents/MacOS/PersonalAssistant"
mkdir -p "$work"
right() { echo "ok   $1"; }
wrong() { echo "FAIL $1"; exit 1; }
same() { if [ "$2" = "$3" ]; then right "$1 is $2"; else wrong "$1 is \"$2\" and should be \"$3\""; fi; }
says() { plutil -extract "$1" raw -o - "$app/Contents/Info.plist"; }

codesign --verify --strict --deep "$app" || wrong "the signature"
right "the signature holds"
codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q com.apple.security.device.audio-input || wrong "it may not use the microphone"
right "it may ask for the microphone"
codesign -dv "$app" 2>&1 | grep -q "flags=.*runtime" || wrong "the hardened runtime is off"
right "the hardened runtime is on"

same "bundle id" "$(says CFBundleIdentifier)" io.github.arj2004.personalassistant
same "version" "$(says CFBundleShortVersionString)" "$("$(dirname "$0")/version.sh")"
same "oldest macOS in Info.plist" "$(says LSMinimumSystemVersion)" 14.4
same "oldest macOS in the program" "$(vtool -show-build "$program" | awk '$1 == "minos" { print $2 }')" 14.4
same "kind of processor" "$(lipo -archs "$program")" arm64
for key in NSMicrophoneUsageDescription NSAudioCaptureUsageDescription; do
  [ -n "$(says $key)" ] || wrong "$key is missing"
done
right "both recording questions have their text"
[ -s "$app/Contents/Resources/$(says CFBundleIconFile).icns" ] || wrong "the icon is missing"
right "the icon is there"
others=$(otool -L "$program" | tail -n +2 | awk '{ print $1 }' | grep -vE '^(/usr/lib/|/System/Library/)' || true)
[ -z "$others" ] || wrong "it needs libraries that aren't part of macOS: $others"
right "it needs only what macOS has"

"$program" --demo "$work/demo" --pictures "$work/pictures" > "$work/output.txt" 2>&1 &
pid=$!
for _ in $(seq 150); do kill -0 $pid 2>/dev/null || break; sleep 1; done
if kill $pid 2>/dev/null; then tail -20 "$work/output.txt"; wrong "it opened, but didn't finish its pictures"; fi
wait $pid || { tail -20 "$work/output.txt"; wrong "it ended with a problem"; }
count=$(find "$work/pictures" -name "*.png" -size +8k | wc -l | tr -d ' ')
[ "$count" -ge 40 ] || wrong "only $count pictures"
right "it opens and draws $count screens"

# The way Finder opens it, through macOS's own check.
open -n -g "$app" --args --demo "$work/demo-2"
sleep 8
pkill -f "$work/demo-2" || wrong "it doesn't stay open when Finder opens it"
right "it stays open when Finder opens it"
