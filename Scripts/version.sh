#!/bin/bash
# Prints the app's version. Resources/Info.plist is the only place it's written.
set -euo pipefail
version=$(sed -nE 's|.*<key>CFBundleShortVersionString</key><string>([0-9]+\.[0-9]+\.[0-9]+)</string>.*|\1|p' "$(dirname "$0")/../Resources/Info.plist")
[ -n "$version" ] || { echo "Resources/Info.plist has no version such as 0.1.0." >&2; exit 1; }
echo "$version"
