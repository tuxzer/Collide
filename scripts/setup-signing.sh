#!/usr/bin/env bash
# Run once on your Mac. Makes the certificate that signs Collide's releases
# and stores it as the repository secret COLLIDE_SIGNING_P12.
#
# Keep ~/.collide-signing: releases signed with a different certificate can't
# be installed by the updater, and need the Accessibility permission again.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=tuxzer/collide
DIR="$HOME/.collide-signing"
P12="$DIR/collide-releases.p12"

mkdir -p "$DIR"; chmod 700 "$DIR"
if [ -f "$P12" ]; then
  echo "Using the certificate you already have in $P12"
else
  scripts/make-cert.sh "$P12"
  echo "Made a certificate in $P12. Keep a backup of it."
fi

if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  base64 -i "$P12" | gh secret set COLLIDE_SIGNING_P12 --repo "$REPO"
  echo "Saved it to GitHub. You're done."
else
  base64 -i "$P12" | pbcopy
  open "https://github.com/$REPO/settings/secrets/actions/new"
  echo "The secret is on your clipboard. On the page that just opened, name it"
  echo "COLLIDE_SIGNING_P12, paste it, and click Add secret."
fi
