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
for package in .build/checkouts/*/; do
  name=$(basename "$package")
  # Only Argmax's own command line tool uses this one.
  [ "$name" != swift-argument-parser ] || continue
  for file in "$package"LICENSE* "$package"NOTICE*; do
    [ ! -f "$file" ] || cp "$file" "$app/Contents/Resources/Licences/$name $(basename "$file" .txt).txt"
  done
done
# Swift looks for a package's own files beside Contents, where macOS doesn't accept a signed app, and stops the app when they
# aren't there. The packages that read databases bring nothing but a privacy manifest, which no program ever opens. With any
# other file this has to be solved before the package can be used.
others=$(find "$products"/*.bundle -type f ! -name PrivacyInfo.xcprivacy ! -name Info.plist 2>/dev/null || true)
[ -z "$others" ] || { echo "error: a package brings files that the app wouldn't find: $others" >&2; exit 1; }
codesign --force --options runtime --entitlements Resources/PersonalAssistant.entitlements \
  --sign "${CODESIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app"
