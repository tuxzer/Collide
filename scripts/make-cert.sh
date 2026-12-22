#!/usr/bin/env bash
# Make a self-signed code signing certificate: scripts/make-cert.sh <out.p12>
# The p12 password is always "collide"; keep the file itself secret.
set -euo pipefail
OUT="$1"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.conf" <<'CONF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Collide Releases
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
# macOS's own openssl: Homebrew's writes p12 files Keychain can't read.
umask 077
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 7300 \
  -config "$TMP/cert.conf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "Collide Releases" -passout pass:collide \
  -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$OUT"
