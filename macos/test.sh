#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
xcrun swiftc -parse-as-library \
  "$root/Sources/AppFiles.swift" "$root/Sources/ProjectIndex.swift" \
  "$root/Sources/TestWorkspace.swift" "$root/Sources/WorkflowModel.swift" "$root/Sources/ArchiveFiles.swift" \
  "$root/Sources/WorkSyncPlan.swift" "$root/Sources/ArchiveWorkflow.swift" "$root/Tests/WorkflowTests.swift" \
  -o "$temporary/check"
"$temporary/check"
xcrun swiftc -parse-as-library -D ARCHIEF_TESTS \
  "$root/Sources/AppFiles.swift" "$root/Sources/ProjectIndex.swift" \
  "$root/Sources/WorkflowModel.swift" "$root/Sources/ArchiveFiles.swift" \
  "$root/Sources/WorkSyncPlan.swift" "$root/Sources/ArchiveWorkflow.swift" "$root/Sources/TestWorkspace.swift" \
  "$root/Sources/WorkflowWorker.swift" "$root/Tests/OfflineWorkflowTests.swift" \
  -o "$temporary/offline"
ARCHIEF_FIXTURE_PARENT="$temporary" "$temporary/offline" --testomgeving
