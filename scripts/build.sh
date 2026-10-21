#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"

configuration="${1:-Debug}"
action="${2:-build}"
if [[ ! "$configuration" =~ ^(Debug|Release)$ || ! "$action" =~ ^(build|build-for-testing)$ ]]; then
    echo 'Usage: scripts/build.sh [Debug|Release] [build|build-for-testing] [xcodebuild arguments...]' >&2
    exit 2
fi
if [[ "$configuration" == Release && "$action" == build-for-testing ]]; then
    echo 'Use Debug for build-for-testing; Release is reserved for the non-debuggable app.' >&2
    exit 2
fi
if [[ $# -gt 0 ]]; then shift; fi
if [[ $# -gt 0 ]]; then shift; fi

derived_data="$project_root/build/DerivedData"
if [[ "$action" == build-for-testing ]]; then
    derived_data="$project_root/build/TestDerivedData"
fi

xcodebuild -project WirePin.xcodeproj -scheme WirePin \
    -configuration "$configuration" -destination 'platform=macOS' \
    -derivedDataPath "$derived_data" "$action" "$@"
