#!/bin/bash
# Fetches the Sparkle release pinned in sparkle.lock into build/vendor (outside
# git), refusing it unless its sha256 matches, and prints the folder. Nothing
# is downloaded when the folder is already there. The app itself never
# downloads anything at runtime: Sparkle ships inside the notarised app.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=sparkle.lock
source "$root/scripts/sparkle.lock"
dest="$root/build/vendor/Sparkle-$SPARKLE_VERSION"
if [[ -d "$dest/Sparkle.framework" && -x "$dest/bin/sign_update" ]]; then echo "$dest"; exit 0; fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/sparkle.tar.xz" "$SPARKLE_URL"
if ! echo "$SPARKLE_SHA256  $tmp/sparkle.tar.xz" | shasum -a 256 -c - >/dev/null 2>&1; then
  echo "✗ Sparkle's archive doesn't match sparkle.lock's sha256; not used" >&2
  exit 1
fi
rm -rf "$dest"
mkdir -p "$dest"
tar -xJf "$tmp/sparkle.tar.xz" -C "$dest" Sparkle.framework bin LICENSE
echo "$dest"
