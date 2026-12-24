#!/bin/bash
# Builds "dist/Personal Assistant.app". Pass "debug" for a faster build without optimisation.
# Set CODESIGN_IDENTITY to sign with your own certificate. Without one the app is signed for this Mac only,
# and macOS asks for the microphone again after each new build.
set -euo pipefail
cd "$(dirname "$0")/.."
config=${1:-release}
swift build -c "$config" --product PersonalAssistant
products=$(swift build -c "$config" --show-bin-path)
app="dist/Personal Assistant.app"
mkdir -p dist
rm -rf "dist/Personal Assistant.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/PersonalAssistant" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
# Drawn from code the first time, then kept.
[ -f Resources/AppIcon.icns ] || swift Scripts/make-icon.swift Resources/AppIcon.icns
cp Resources/AppIcon.icns "$app/Contents/Resources/"
# The licences of the packages inside the program ask to travel with it.
mkdir "$app/Contents/Resources/Licences"
for file in LICENSE NOTICES; do
  cp ".build/checkouts/WhisperKit/$file" "$app/Contents/Resources/Licences/WhisperKit $file.txt"
done
# No package here has files of its own. Swift looks for those beside Contents, where macOS doesn't accept a signed
# app, and stops the app when they aren't there. So this has to be solved before such a package can be used.
bundles=$(find "$products" -maxdepth 1 -name "*.bundle")
[ -z "$bundles" ] || { echo "error: a package brings files that the app wouldn't find: $bundles" >&2; exit 1; }
codesign --force --options runtime --entitlements Resources/PersonalAssistant.entitlements \
  --sign "${CODESIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app"
