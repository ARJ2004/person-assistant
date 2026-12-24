#!/bin/bash
# Plays a recording on a Retina screen, in every window that shows one, and fails if the app doesn't live to the end.
# usage: rehearse.sh <the program> <retina-screen> <seconds>
set -uo pipefail
app=$1 retina=$2 seconds=$3 work=$(mktemp -d) failed=0
"$retina" > "$work/screen.txt" & screen=$!
trap 'kill $screen 2>/dev/null' EXIT
for _ in $(seq 20); do grep -q main= "$work/screen.txt" && break; sleep 1; done
cat "$work/screen.txt"
play() {
  name="$1-$2"
  if "$app" --demo "$work/$name" --rehearse "$seconds" --part "$1" --extra-height "$2" > "$work/$name.txt" 2>&1 && grep -q "scale 2.0" "$work/$name.txt"
  then echo "ok   $name"; else echo "::error::The app didn't live through $name"; tail -5 "$work/$name.txt"; touch "$work/failed"; fi
}
# Each round at the same time, because they only wait for the clock. The main window gets the keyboard alone.
for part in panel menu; do for extra in 0 0.3 0.7; do play $part $extra & jobs+=($!); done; done
wait "${jobs[@]}"
play window 0.3
play all 0.3
if [ -e "$work/failed" ]; then
  sleep 10
  for report in ~/Library/Logs/DiagnosticReports/PersonalAssistant*.ips; do [ -f "$report" ] && tail -n +2 "$report" | head -c 6000; done
  exit 1
fi
