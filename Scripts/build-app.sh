#!/bin/bash
# Builds "dist/Person Assistant.app". Pass "debug" for a faster build without optimisation.
# Set CODESIGN_IDENTITY to sign with your own certificate. Without one the app is signed for this Mac only,
# and macOS asks for the microphone again after each new build.
set -euo pipefail
cd "$(dirname "$0")/.."
config=${1:-release}
swift build -c "$config" --product PersonAssistant
products=$(swift build -c "$config" --show-bin-path)
app="dist/Person Assistant.app"
mkdir -p dist
rm -rf "dist/Person Assistant.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/PersonAssistant" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
# Drawn from code the first time, then kept.
[ -f Resources/AppIcon.icns ] || swift Scripts/make-icon.swift Resources/AppIcon.icns
cp Resources/AppIcon.icns "$app/Contents/Resources/"
# Packages with resources put them in bundles beside the program.
find "$products" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$app/Contents/Resources/" \;
codesign --force --options runtime --entitlements Resources/PersonAssistant.entitlements \
  --sign "${CODESIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app"
