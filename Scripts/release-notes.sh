#!/bin/bash
# Prints the notes of the current version from CHANGELOG.md, with how to open an app that isn't notarized.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(Scripts/version.sh)
notes=$(awk -v start="## $version" 'index($0, "## ") == 1 { on = index($0, start) == 1 && substr($0, length(start) + 1) !~ /^[0-9]/; next } on' CHANGELOG.md)
[ -n "${notes//[[:space:]]/}" ] || { echo "CHANGELOG.md has nothing about $version." >&2; exit 1; }
echo "$notes"
cat <<'END'

## Opening the download

Needs a Mac with Apple silicon and macOS 14.4 or later. The app isn't notarized by Apple, so macOS blocks it the first time. Move it to Applications, open it once, then go to System Settings, Privacy & Security, and choose Open Anyway. Building it yourself with `Scripts/install.sh` avoids this.
END
