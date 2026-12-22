#!/usr/bin/env bash
# End-to-end test of the updater, on a throwaway macOS CI machine: installs
# 0.0.1, updates it to 0.0.2, and checks that the Accessibility permission
# given to 0.0.1 still holds. Also checks that a badly signed update is refused.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${CI:-}" ] || { echo "Only for CI machines: it edits the permission database." >&2; exit 1; }

T="$(cd "$(mktemp -d)" && pwd -P)"
APP="$T/Applications/Collide.app"
mkdir -p "$T/Applications"
fail() { echo "FAILED: $*" >&2; exit 1; }
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist"; }

scripts/make-cert.sh "$T/test.p12"
scripts/ci-import-cert.sh "$T/test.p12" "$T/cert.pem"

# publish <version> <identity>: a zip plus the JSON GitHub would answer with.
publish() {
  mkdir -p "$T/$1"
  COLLIDE_VERSION="$1" COLLIDE_SIGN_IDENTITY="$2" scripts/bundle.sh >/dev/null
  ditto -c -k --keepParent build/Collide.app "$T/$1/Collide-$1.zip"
  echo "{\"tag_name\":\"v$1\",\"assets\":[{\"name\":\"Collide-$1.zip\",\"browser_download_url\":\"file://$T/$1/Collide-$1.zip\"}]}" \
    > "$T/$1/latest.json"
}
publish 0.0.1 "Collide Releases"
publish 0.0.2 "Collide Releases"
publish 0.0.3 -
scripts/bundle.sh >/dev/null # leave the normal build behind

# From here on the certificate is unknown to the machine, as it is on a user's Mac.
# (Without the first line, macOS waits for someone to type a password.)
sudo security authorizationdb write com.apple.trust-settings.admin allow 2>/dev/null
sudo security remove-trusted-cert -d "$T/cert.pem"
security list-keychains -d user -s login.keychain-db
[ "$(security find-identity -v -p codesigning | grep -c "Collide Releases")" = 0 ] || fail "certificate is still trusted"

ditto -x -k "$T/0.0.1/Collide-0.0.1.zip" "$T/Applications"

# What macOS stores when you switch Collide on under Accessibility.
codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^designated => //p' > "$T/requirement"
echo "Signing requirement: $(cat "$T/requirement")"
csreq -r "$T/requirement" -b "$T/requirement.bin"
sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "INSERT OR REPLACE INTO access
  (service, client, client_type, auth_value, auth_reason, auth_version, csreq, indirect_object_identifier_type, indirect_object_identifier, flags)
  VALUES ('kTCCServiceAccessibility', 'com.tuxzer.collide', 0, 2, 4, 1, X'$(xxd -p "$T/requirement.bin" | tr -d '\n')', 0, 'UNUSED', 0);"
sudo killall tccd || true

quit() { pkill -x Collide || true; while pgrep -x Collide >/dev/null; do sleep 0.2; done; }
# launch_log: open the app normally and print the line it logs at startup.
launch_log() {
  quit
  rm -f "$T/out"; touch "$T/out"
  open --env COLLIDE_VERBOSE=1 --env NSUnbufferedIO=YES --stdout "$T/out" "$APP"
  for _ in $(seq 50); do grep -m1 "accessibility" "$T/out" && break; sleep 0.2; done
  quit
}

LOG="$(launch_log)"; echo "$LOG"
[[ "$LOG" == *"0.0.1, accessibility granted"* ]] || fail "0.0.1 should start with the permission"

"$APP/Contents/MacOS/Collide" --update-from "file://$T/0.0.2/latest.json" || fail "update to 0.0.2"
[ "$(version)" = 0.0.2 ] || fail "still on $(version)"
for _ in $(seq 50); do pgrep -x Collide >/dev/null && break; sleep 0.2; done
pgrep -x Collide >/dev/null || fail "Collide didn't reopen after the update"
echo "Updated to 0.0.2 and reopened"

LOG="$(launch_log)"; echo "$LOG"
[[ "$LOG" == *"0.0.2, accessibility granted"* ]] || fail "0.0.2 lost the permission"

if "$APP/Contents/MacOS/Collide" --update-from "file://$T/0.0.3/latest.json"; then fail "badly signed update was accepted"; fi
[ "$(version)" = 0.0.2 ] || fail "badly signed update was installed"
echo "Badly signed update refused"

# Control: without the matching signature the permission really is lost.
rm -rf "$APP"; ditto -x -k "$T/0.0.3/Collide-0.0.3.zip" "$T/Applications"
LOG="$(launch_log)"; echo "$LOG"
[[ "$LOG" == *"0.0.3, accessibility not granted"* ]] || fail "control: expected the permission to be lost"
echo "Update test passed"
