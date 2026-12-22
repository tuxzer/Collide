#!/usr/bin/env bash
# End-to-end test: runs Collide and drags real windows with a simulated mouse.
# Needs a logged-in Mac whose terminal is allowed to control the computer
# (Accessibility). It takes over the mouse for about a minute and a half.
#   scripts/e2e.sh [path/to/Collide.app]
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:-build/Collide.app}"
LOG="build/e2e-collide.log"
mkdir -p build

swift build -c release --product CollideE2E
DRIVER="$(swift build -c release --show-bin-path)/CollideE2E"

COLLIDE_VERBOSE=1 "$APP/Contents/MacOS/Collide" > "$LOG" 2>&1 &
COLLIDE=$!
trap 'kill $COLLIDE 2>/dev/null || true' EXIT
sleep 3

STATUS=0
"$DRIVER" || STATUS=$?
if [ $STATUS -ne 0 ]; then
  echo; echo "--- Collide's log ---"
  grep -vE "^\[collide\] (update|focus|move |resize)" "$LOG" | tail -150 || true
fi
exit $STATUS
