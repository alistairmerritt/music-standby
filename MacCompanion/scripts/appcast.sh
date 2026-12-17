#!/bin/bash
# The Mac app's update feed for GitHub Releases (Sparkle, 16 December 2026).
#
#   scripts/appcast.sh VERSION [--beta]
#
# Run after release.sh, before publishing. Takes build/release/Second-Chair-VERSION.zip
# and the current feed (download it first from the latest full release:
#   gh release download --pattern appcast.xml --dir build/release --clobber
# ), adds this version, and signs the archive and the whole feed with the
# owner's update key: the one Sparkle's generate_keys keeps in the login
# Keychain (MSB_SPARKLE_KEY_FILE names a key file instead, for tests only).
# Writes build/release/appcast.xml. Publishing stays a separate, approved step:
#   stable: gh release create mac-vVERSION <zip> build/release/appcast.xml --target main ...
#   beta:   gh release create mac-vVERSION <zip> --prerelease --target main ...
#           then gh release upload <latest full release> build/release/appcast.xml --clobber
# A beta item carries <sparkle:channel>beta</sparkle:channel>: only Macs that
# asked for betas (MSBBetaUpdates) see it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
version=${1:?version, such as 0.6.0}
channel=()
[[ "${2:-}" == --beta ]] && channel=(--channel beta)
sparkle=$("$root/scripts/fetch-sparkle.sh")
release="$root/build/release"
zip="$release/Second-Chair-$version.zip"
[[ -f "$zip" ]] || { echo "✗ no $zip (run release.sh first)" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto "$zip" "$work/"
if [[ -f "$release/appcast.xml" ]]; then
  cp "$release/appcast.xml" "$work/appcast.xml"
else
  echo "› no current appcast in build/release: starting a new one"
fi
key=()
[[ -n "${MSB_SPARKLE_KEY_FILE:-}" ]] && key=(--ed-key-file "$MSB_SPARKLE_KEY_FILE")
# Earlier items keep their own release's URL; only this version's is set here.
"$sparkle/bin/generate_appcast" ${key[@]+"${key[@]}"} ${channel[@]+"${channel[@]}"} --maximum-deltas 0 \
  --download-url-prefix "https://github.com/alistairmerritt/music-standby/releases/download/mac-v$version/" \
  -o "$work/appcast.xml" "$work"
cp "$work/appcast.xml" "$release/appcast.xml"
grep -q 'sparkle-signatures' "$release/appcast.xml" || { echo "✗ the feed isn't signed" >&2; exit 1; }
echo "› $release/appcast.xml: $version${channel[@]+ (beta)} added, archive and feed signed"
