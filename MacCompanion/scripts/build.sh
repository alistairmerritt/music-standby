#!/bin/bash
# Builds the Mac companion with swiftc, without SwiftPM or an Xcode project.
#
#   scripts/build.sh            the app, msbctl and the test runner
#   scripts/build.sh core       StandByProtocol and CompanionCore only
#
# The relay host is built into the app's Info.plist (MSBRelayHost) from
# MSB_RELAY_HOST, or else the first line of ~/.config/second-chair/relay-host,
# which is outside every checkout so it can't be committed. Without one the app
# uses `relayURL` from its defaults, else the mock.
#
# MSB_RELEASE=1, set by scripts/release.sh: optimised, hardened runtime and a
# secure timestamp, as notarisation requires.
#
# Output in MacCompanion/.build/swiftc; the app at MacCompanion/build/Second Chair.app,
# signed with your Apple Development identity so keychain and Automation
# approvals survive rebuilds (ad-hoc when there is none; see the codesign step).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
protocol=$root/../Shared/StandByProtocol
source "$root/scripts/toolchain.sh"
out=$root/.build/swiftc
mkdir -p "$out"
what=${1:-all}

sign_flags=()
if [[ "${MSB_RELEASE:-0}" == 1 ]]; then
  common+=(-O)
  sign_flags=(--options runtime --timestamp)
fi
relay_host=${MSB_RELAY_HOST:-$(head -n 1 "$HOME/.config/second-chair/relay-host" 2>/dev/null | tr -d '[:space:]' || true)}

echo "› toolchain: $toolchain ($(basename "$sdk"))${MSB_RELEASE:+, release}"

library() {   # name, sources...
  local name=$1; shift
  echo "› $name"
  swiftc "${common[@]}" -parse-as-library -enable-testing -module-name "$name" \
    -emit-library -static -emit-module -emit-module-path "$out/$name.swiftmodule" \
    -I "$out" "$@" -o "$out/lib$name.a"
}

library StandByProtocol "$protocol"/Sources/StandByProtocol/*.swift
library CompanionCore $(find "$root/Sources/CompanionCore" -name '*.swift')
[[ "$what" == core ]] && exit 0

# Sparkle, the app's updater (16 December 2026): pinned and checked against its
# sha256 (scripts/sparkle.lock), fetched once into build/vendor. Only the app links it.
sparkle=$("$root/scripts/fetch-sparkle.sh")

link=(-I "$out" -L "$out" -lCompanionCore -lStandByProtocol)

echo "› msbctl"
swiftc "${common[@]}" -module-name msbctl "${link[@]}" "$root"/Sources/msbctl/*.swift -o "$out/msbctl"

echo "› MusicStandBy"
# The app's Shortcuts action (App Intents) needs metadata that Xcode makes from
# the compiler's const values; the same steps run by hand below.
app_sources=("$root"/Sources/MusicStandBy/*.swift)
echo '["AppEntity","AppEnum","AppIntent","AppShortcutsProvider","DynamicOptionsProvider","EntityQuery","IntentValueQuery","Resolver","TransientEntity"]' \
  > "$out/MusicStandBy_const_extract_protocols.json"
swiftc "${common[@]}" -parse-as-library -module-name MusicStandBy "${link[@]}" -wmo \
  -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -emit-const-values-path "$out/MusicStandBy.swiftconstvalues" \
  -const-gather-protocols-list "$out/MusicStandBy_const_extract_protocols.json" \
  -Xlinker -dependency_info -Xlinker "$out/MusicStandBy_dependency_info.dat" \
  "${app_sources[@]}" -o "$out/MusicStandBy"

echo "› CompanionCoreTests"
swiftc "${common[@]}" "${testflags[@]}" -parse-as-library -module-name CompanionCoreTests "${link[@]}" \
  "$root"/Tests/CompanionCoreTests/*.swift "$protocol/scripts/TestMain.swift" -o "$out/CompanionCoreTests"

# MSB_APP_PATH puts the app elsewhere; release.sh uses it so a Developer ID build
# never replaces the development one, whose signature the approvals belong to.
app=${MSB_APP_PATH:-"$root/build/Second Chair.app"}
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$out/MusicStandBy" "$app/Contents/MacOS/MusicStandBy"
cp "$root/Resources/Info.plist" "$app/Contents/Info.plist"
# The host itself isn't printed, so it stays out of logs as well as the repository.
if [[ -n "$relay_host" ]]; then
  plutil -insert MSBRelayHost -string "$relay_host" "$app/Contents/Info.plist"
  echo "› relay host built in"
else
  echo "› no relay host built in: the app uses relayURL from its defaults, else the mock"
fi
printf 'APPL????' > "$app/Contents/PkgInfo"
# Sparkle inside the app, its symlinks kept (Sparkle's setup guide). Its XPC
# services are for sandboxed apps, and Second Chair isn't one.
mkdir -p "$app/Contents/Frameworks"
ditto "$sparkle/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
rm -rf "$app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$app/Contents/Frameworks/Sparkle.framework/XPCServices"
# Sparkle's licence (MIT-style, with bsdiff's and others' notices) ships with the app, as it requires.
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle LICENSE.txt"
# The update signing key's public half, from MSB_SPARKLE_PUBLIC_KEY or the first line of
# ~/.config/second-chair/sparkle-public-key. Without one the app doesn't update itself.
# The private half lives only in the owner's login Keychain.
sparkle_key=${MSB_SPARKLE_PUBLIC_KEY:-$(head -n 1 "$HOME/.config/second-chair/sparkle-public-key" 2>/dev/null | tr -d '[:space:]' || true)}
if [[ -n "$sparkle_key" ]]; then
  plutil -insert SUPublicEDKey -string "$sparkle_key" "$app/Contents/Info.plist"
  echo "› updates: signing key built in"
else
  echo "› updates: no signing key, so this build doesn't update itself"
fi
# Test builds only (MSB_UPDATE_TEST=1): defaults may point the updater at a test appcast.
if [[ "${MSB_UPDATE_TEST:-0}" == 1 ]]; then
  plutil -insert MSBAllowFeedOverride -bool true "$app/Contents/Info.plist"
  echo "› updates: test build, its appcast can be overridden"
fi
# The icon is an Icon Composer document; actool, which only Xcode has, turns it
# into Assets.car (macOS 26 and later) and AppIcon.icns (earlier systems).
if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool "$root/Resources/AppIcon.icon" --compile "$app/Contents/Resources" \
    --platform macosx --target-device mac --minimum-deployment-target 14.0 --app-icon AppIcon \
    --output-partial-info-plist "$out/AppIcon-Info.plist" --output-format human-readable-text \
    | grep -E "error|warning" || true
else
  echo "› no actool (Command Line Tools only): the app has no icon"
fi
# App Intents metadata (Contents/Resources/Metadata.appintents), as Xcode's
# build does it: without it macOS doesn't offer the Shortcuts action. The
# processor finds AppIntents.framework in the linker's dependency info, written
# above, and skips the extraction without it.
if [[ "$toolchain" == xcode ]] && processor=$(xcrun --find appintentsmetadataprocessor 2>/dev/null); then
  printf '%s\n' "${app_sources[@]}" > "$out/MusicStandBy.SwiftFileList"
  echo "$out/MusicStandBy.swiftconstvalues" > "$out/MusicStandBy.SwiftConstValuesFileList"
  : > "$out/MusicStandBy.EmptyMetadataFileList"
  "$processor" --toolchain-dir "$(cd "$(dirname "$(xcrun --find swiftc)")/../.." && pwd)" \
    --module-name MusicStandBy --sdk-root "$sdk" --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
    --platform-family macOS --deployment-target "${target##*macos}" --bundle-identifier com.alistairmerritt.MusicStandBy.Mac \
    --output "$app/Contents/Resources" --target-triple "$target" --binary-file "$app/Contents/MacOS/MusicStandBy" \
    --dependency-file "$out/MusicStandBy_dependency_info.dat" --stringsdata-file "$out/ExtractedAppShortcutsMetadata.stringsdata" \
    --source-file-list "$out/MusicStandBy.SwiftFileList" --metadata-file-list "$out/MusicStandBy.EmptyMetadataFileList" \
    --static-metadata-file-list "$out/MusicStandBy.EmptyMetadataFileList" \
    --swift-const-vals-list "$out/MusicStandBy.SwiftConstValuesFileList" \
    --compile-time-extraction --deployment-aware-processing --no-app-shortcuts-localization \
    > "$out/appintents.log" 2>&1 || { tail -5 "$out/appintents.log"; echo "✗ App Intents metadata failed" >&2; exit 1; }
  echo "› App Intents metadata (the Continue from iPhone Shortcuts action)"
else
  echo "› no appintentsmetadataprocessor (Command Line Tools only): no Shortcuts action"
fi
# Signed with the first Apple Development identity when there is one: an ad-hoc
# signature is a new identity every build, so macOS asks again for the keychain
# item and for Automation of Music after each rebuild. MSB_SIGN_IDENTITY
# overrides it; "-" forces ad-hoc.
identity=${MSB_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development: / { print $2; exit }')}
# (Bash 3.2 calls an empty array unbound under set -u, hence the ${…+…}.)
# Sparkle's own parts first, inside-out, with the app's identity: hardened
# runtime's library validation loads only code from the same team.
framework="$app/Contents/Frameworks/Sparkle.framework"
for part in "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework"; do
  codesign --force --sign "${identity:--}" ${sign_flags[@]+"${sign_flags[@]}"} "$part" 2>&1 | grep -v "replacing existing signature" || true
done
codesign --force --sign "${identity:--}" ${sign_flags[@]+"${sign_flags[@]}"} \
  --entitlements "$root/Resources/MusicStandBy.entitlements" "$app" 2>&1 | grep -v "replacing existing signature" || true
codesign --verify --strict "$app"
echo "› $app"
