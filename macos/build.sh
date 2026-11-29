#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
output="${1:-$root/build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
app="$output/Werkmap-back-up.app"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
# Recreate the bundle so old helper executables and agent plists are removed.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Library/LaunchAgents"

for architecture in arm64 x86_64; do
  xcrun swiftc -parse-as-library -O -sdk "$sdk" \
    -target "$architecture-apple-macos13.0" \
    "$root/Sources/AppFiles.swift" "$root/Sources/BackupApp.swift" \
    "$root/Sources/ProjectIndex.swift" "$root/Sources/ProjectPlanner.swift" \
    "$root/Sources/FolderFiles.swift" "$root/Sources/WorkflowModel.swift" \
    "$root/Sources/ArchiveFiles.swift" "$root/Sources/ArchiveWorkflow.swift" \
    "$root/Sources/WorkflowWorker.swift" "$root/Sources/WorkflowView.swift" -o "$output/backup-$architecture"
done
xcrun lipo -create "$output/backup-arm64" "$output/backup-x86_64" \
  -output "$app/Contents/MacOS/WerkmapBackup"
/bin/cp "$root/Info.plist" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :BuildTimestamp string $(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
  "$app/Contents/Info.plist"
/bin/cp "$root/Resources/WerkmapBackup.icns" "$app/Contents/Resources/"
/bin/cp "$root"/LaunchAgents/*.plist "$app/Contents/Library/LaunchAgents/"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/ditto -c -k --keepParent "$app" "$output/.Werkmap-back-up.zip"
/bin/mv -f "$output/.Werkmap-back-up.zip" "$output/Werkmap-back-up.zip"
printf '%s\n' "$output/Werkmap-back-up.zip"
