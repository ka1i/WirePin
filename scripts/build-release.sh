#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
set -euo pipefail

[[ $# -eq 0 ]] || { echo "Usage: $0" >&2; exit 2; }
project_root="$(cd "$(dirname "$0")/.." && pwd)"
readonly project_root
source "$project_root/scripts/release/artifact-support.sh"
artifact_lock "$project_root" "$project_root/scripts/build-release.sh" "$@"

version=$(/usr/bin/awk -F= '/^[[:space:]]*MARKETING_VERSION[[:space:]]*=/ { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2 }' "$project_root/Config/Versions.xcconfig")
build_number=$(/usr/bin/awk -F= '/^[[:space:]]*CURRENT_PROJECT_VERSION[[:space:]]*=/ { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2 }' "$project_root/Config/Versions.xcconfig")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build_number" =~ ^[0-9]+$ ]] || artifact_die "Invalid release version configuration."
readonly version build_number
readonly output_dir="$project_root/build/release"
readonly helper_relative="Contents/Library/HelperTools/com.ixayda.WirePin.helper"

task_work=""
cleanup() {
  local task_status=$?
  trap - EXIT
  if [[ -n "$task_work" ]]; then
    /bin/rm -rf "$task_work" || task_status=1
  fi
  exit "$task_status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
task_work=$(/usr/bin/mktemp -d "$project_root/build/.release.XXXXXX")
readonly derived_data="$task_work/DerivedData"
readonly staged_release="$task_work/output"
readonly staged_app="$staged_release/WirePin.app"
/bin/mkdir -p "$staged_release"

# Use the same revision producer as the Xcode scheme, including unique hash abbreviation.
/bin/bash "$project_root/scripts/record-source-revision.sh" "$project_root" \
  "$task_work/GitRevision.txt" "$task_work/FullGitRevision.txt"
git_commit=$(/bin/cat "$task_work/FullGitRevision.txt")
git_revision=$(/bin/cat "$task_work/GitRevision.txt")
[[ "$git_commit" =~ ^[0-9a-f]{40}$ && -n "$git_revision" ]] || artifact_die "Release requires a readable Git checkout."
git_dirty=false
[[ "$git_revision" != *-dev ]] || git_dirty=true
readonly git_commit git_revision git_dirty

# Xcode signs the helper before its identity is compiled into the App.
# Re-signing it after the build would invalidate that embedded identity.
/usr/bin/xcodebuild \
  -project "$project_root/WirePin.xcodeproj" \
  -scheme WirePin \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived_data" \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM= \
  build

readonly built_app="$derived_data/Build/Products/Release/WirePin.app"
[[ -d "$built_app" && -x "$built_app/$helper_relative" ]] || artifact_die "Release products were not found."
/usr/bin/ditto "$built_app" "$staged_app"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$staged_app"
/usr/bin/codesign --verify --strict --verbose=2 "$staged_app/$helper_relative"

built_version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$staged_app/Contents/Info.plist")
built_number=$(/usr/bin/plutil -extract CFBundleVersion raw "$staged_app/Contents/Info.plist")
[[ "$built_version" == "$version" && "$built_number" == "$build_number" ]] || artifact_die "Built App version differs from release configuration."
[[ "$(cat "$staged_app/Contents/Resources/GitRevision.txt")" == "$git_revision" && \
   "$(cat "$staged_app/Contents/Resources/FullGitRevision.txt")" == "$git_commit" ]] || artifact_die "Built App revision differs from release source."

app_architectures=$(artifact_architectures "$staged_app/Contents/MacOS/WirePin")
helper_architectures=$(artifact_architectures "$staged_app/$helper_relative")
app_hash=$(artifact_hash "$staged_app/Contents/MacOS/WirePin")
helper_hash=$(artifact_hash "$staged_app/$helper_relative")
app_requirement=$(artifact_requirement "$staged_app")
helper_requirement=$(artifact_requirement "$staged_app/$helper_relative")
{
  echo 'manifest_format=1'
  echo "version=$version"
  echo "build=$build_number"
  echo "git_commit=$git_commit"
  echo "git_revision=$git_revision"
  echo "git_dirty=$git_dirty"
  echo 'identity=adhoc'
  echo "app_sha256=$app_hash"
  echo "helper_sha256=$helper_hash"
  echo "app_architectures=$app_architectures"
  echo "helper_architectures=$helper_architectures"
  echo "app_requirement=$app_requirement"
  echo "helper_requirement=$helper_requirement"
} > "$staged_release/manifest.txt"
artifact_publish "$project_root" "$staged_release" "$output_dir"
echo "Signed release: $output_dir/WirePin.app"
echo "Manifest: $output_dir/manifest.txt"
