#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
xcrun swiftc -parse-as-library \
  "$root/Sources/AppFiles.swift" "$root/Sources/ProjectIndex.swift" \
  "$root/Sources/WorkflowModel.swift" "$root/Sources/ArchiveFiles.swift" \
  "$root/Sources/ArchiveWorkflow.swift" "$root/Tests/WorkflowTests.swift" \
  -o "$temporary/check"
"$temporary/check"
