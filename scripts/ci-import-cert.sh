#!/usr/bin/env bash
# Load a signing certificate from make-cert.sh into a fresh keychain, so
# codesign can use it: scripts/ci-import-cert.sh <file.p12> [cert.pem]
# The certificate itself is written to cert.pem, if given.
# For throwaway CI machines only: it changes the keychain search list and trust settings.
set -euo pipefail
[ -n "${CI:-}" ] || { echo "Only for CI machines." >&2; exit 1; }
P12="$1"
KEYCHAIN="$(mktemp -d)/collide.keychain-db"
security create-keychain -p ci "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN" # no auto-lock
security unlock-keychain -p ci "$KEYCHAIN"
security import "$P12" -k "$KEYCHAIN" -P collide -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k ci "$KEYCHAIN" >/dev/null
security list-keychains -d user -s "$KEYCHAIN" login.keychain-db
# codesign only picks identities whose certificate is trusted for signing.
CERT="${2:-$(mktemp)}"
security find-certificate -c "Collide Releases" -p "$KEYCHAIN" > "$CERT"
sudo security add-trusted-cert -d -r trustRoot -p codeSign -k /Library/Keychains/System.keychain "$CERT"
security find-identity -v -p codesigning "$KEYCHAIN"
