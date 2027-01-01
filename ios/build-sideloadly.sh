#!/usr/bin/env bash
# Build the iOS device executable. Sideloadly applies the user's signing identity locally.
set -euo pipefail
cd "$(dirname "$0")"
root="$PWD"
work="$(mktemp -d "$RUNNER_TEMP/hunter.XXXXXXXX")"
# In the long check, start iOS Simulator first. While its app is terminated,
# the test invokes this script once with --phone-only on the original project.
if [[ "${GITHUB_REPOSITORY:-}" == "a20739016-bit/wi-fi-hunter-iphone" && "$#" == 0 ]]; then
  subject="$(git -C "$root" log -1 --pretty=%s)"
  if [[ "$subject" == *"[radius-long]"* ]]; then
    mkdir -p "$root/../out"
    exec python3 -u "$root/test-radius-simulator.py" "$work" "$root/../out" 990
  fi
fi
xcodebuild -version
# Exercise the exact iOS transport logic with native macOS CryptoKit. No simulator.
xcrun swiftc -D STREET_CHECK Hunter/StreetFrames.swift Hunter/StreetLink.swift Hunter/StreetRoutes.swift StreetCheck.swift -o "$work/street-check"
"$work/street-check" > "$work/street-check.txt"
core=()
for file in Hunter/*.swift; do
  if [[ "$file" != Hunter/StreetRadio.swift ]] && ! grep -Eq '^import (SwiftUI|UIKit|NearbyConnections|CoreLocation|CoreBluetooth|NearbyInteraction|CoreMotion|Combine)' "$file"; then
    core+=("$file")
  fi
done
xcrun swiftc -D BOOK_CHECK "${core[@]}" BookCheck.swift -o "$work/book-check"
"$work/book-check" >> "$work/street-check.txt"
cat "$work/street-check.txt"
xcodegen generate --spec project.yml
xcodebuild -quiet -project NearbyHunter.xcodeproj -scheme Hunter -configuration Release \
  -sdk iphoneos -destination "generic/platform=iOS" -derivedDataPath "$work/dd" \
  -jobs 3 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO \
  DEBUG_INFORMATION_FORMAT=dwarf build
mkdir -p "$work/Payload"
app="$work/Payload/Hunter.app"
ditto "$work/dd/Build/Products/Release-iphoneos/Hunter.app" "$app"
test -s "$app/THIRD_PARTY_NOTICES.txt"
test ! -e "$app/embedded.mobileprovision"
plutil -lint "$app/Info.plist"
xcrun lipo "$app/Hunter" -verify_arch arm64
xcrun vtool -show-build "$app/Hunter"
if [[ -d "$app/Frameworks" ]]; then
  for item in "$app"/Frameworks/*.framework "$app"/Frameworks/*.dylib; do
    if [[ -e "$item" ]]; then codesign --force --sign - --timestamp=none "$item"; fi
  done
fi
codesign --force --sign - --timestamp=none --entitlements Hunter/Hunter.entitlements "$app"
codesign --verify --deep --strict "$app"
cd "$work"
mkdir -p "$root/../out"
dest="$root/../out"
cp "$work/street-check.txt" "$dest/"
zip -qry "$dest/Hunter.ipa" Payload
cd "$dest"
unzip -tq Hunter.ipa
python3 "$root/../tools/verify-sideloadly.py" Hunter.ipa
shasum -a 256 Hunter.ipa > SHA256SUMS.txt
printf '%s\n' "$GITHUB_SHA" > commit.txt
cat SHA256SUMS.txt

# The simulator and the device app have separate source/derived directories.
# Only the disposable simulator copy includes the synthetic test controller.
if [[ "${GITHUB_REPOSITORY:-}" == "a20739016-bit/wi-fi-hunter-iphone" && "$#" == 0 ]]; then
  subject="$(git -C "$root" log -1 --pretty=%s)"
  if [[ "$subject" == *"[radius-qa]"* ]]; then
    hold=5
    python3 -u "$root/test-radius-simulator.py" "$work" "$dest" "$hold"
  fi
fi
