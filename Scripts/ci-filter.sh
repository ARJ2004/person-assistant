#!/bin/bash
# Keeps errors, warnings from our own code and the last lines of a build log.
set -uo pipefail
log=$(mktemp)
cat > "$log"
grep -E "(Sources|Tests)/.*(error|warning):" "$log" | sort -u | head -80
echo "----"
tail -15 "$log"
if grep -qE "error:|fatalError" "$log"; then exit 1; fi
