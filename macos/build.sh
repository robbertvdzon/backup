#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
output="${1:-$root/build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
app="$output/Archief.app"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
# Recreate the bundle so old helper executables and agent plists are removed.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Library/LaunchAgents"

for architecture in arm64 x86_64; do
  xcrun swiftc -parse-as-library -O -sdk "$sdk" \
    -target "$architecture-apple-macos13.0" \
    "$root"/Sources/*.swift -o "$output/backup-$architecture"
done
xcrun lipo -create "$output/backup-arm64" "$output/backup-x86_64" \
  -output "$app/Contents/MacOS/WerkmapBackup"
/bin/cp "$root/Info.plist" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :BuildTimestamp string $(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
  "$app/Contents/Info.plist"
if [[ "${ARCHIEF_START_IN_TEST:-0}" == "1" ]]; then
  /usr/libexec/PlistBuddy -c "Add :ArchiefStartsInTestEnvironment bool true" "$app/Contents/Info.plist"
fi
/bin/cp "$root/Resources/WerkmapBackup.icns" "$app/Contents/Resources/"
/bin/cp "$root"/LaunchAgents/*.plist "$app/Contents/Library/LaunchAgents/"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/ditto -c -k --keepParent "$app" "$output/.Archief.zip"
/bin/mv -f "$output/.Archief.zip" "$output/Archief.zip"
printf '%s\n' "$output/Archief.zip"
