#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
# Package a verified Release while preserving its installation-bound cdhash.
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
readonly project_root
skip_build=false
mount_layout=true
for argument in "$@"; do
  case "$argument" in
    --skip-build) skip_build=true ;;
    --no-mount) mount_layout=false ;;
    *) echo "Usage: $0 [--skip-build] [--no-mount]" >&2; exit 2 ;;
  esac
done
source "$project_root/scripts/release/artifact-support.sh"
artifact_lock "$project_root" "$project_root/scripts/package-dmg.sh" "$@"
if [[ "$skip_build" != true ]]; then
  /bin/bash "$project_root/scripts/build-release.sh"
fi

readonly release_dir="$project_root/build/release"
readonly app="$release_dir/WirePin.app"
readonly helper_relative="Contents/Library/HelperTools/com.ixayda.WirePin.helper"
readonly release_manifest="$release_dir/manifest.txt"
[[ -d "$app" && -f "$release_manifest" ]] || artifact_die "Run scripts/build-release.sh first."
[[ -f "$app/Contents/Resources/AppIcon.icns" ]] || artifact_die "AppIcon.icns is missing."
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/codesign --verify --strict "$app/$helper_relative"

version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build_number=$(/usr/bin/plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build_number" =~ ^[0-9]+$ ]] || artifact_die "Invalid App version."
manifest_format=$(artifact_field "$release_manifest" manifest_format)
[[ "$manifest_format" == 1 ]] || artifact_die "Unsupported manifest format; rebuild Release."
manifest_version=$(artifact_field "$release_manifest" version)
manifest_build=$(artifact_field "$release_manifest" build)
[[ "$manifest_version" == "$version" && "$manifest_build" == "$build_number" ]] || artifact_die "Release manifest version mismatch."
manifest_commit=$(artifact_field "$release_manifest" git_commit)
manifest_revision=$(artifact_field "$release_manifest" git_revision)
app_commit=$(/bin/cat "$app/Contents/Resources/FullGitRevision.txt")
app_revision=$(/bin/cat "$app/Contents/Resources/GitRevision.txt")
[[ "$manifest_commit" =~ ^[0-9a-f]{40}$ &&
   "$manifest_revision" =~ ^[0-9a-f]{7,40}(-dev)?$ &&
   "$manifest_commit" == "$app_commit" &&
   "$manifest_revision" == "$app_revision" &&
   "$manifest_commit" == "${manifest_revision%-dev}"* ]] || artifact_die "Release manifest source revision mismatch."
manifest_dirty=$(artifact_field "$release_manifest" git_dirty)
expected_dirty=false
[[ "$app_revision" != *-dev ]] || expected_dirty=true
[[ "$manifest_dirty" == "$expected_dirty" ]] || artifact_die "Release manifest dirty state mismatch."
manifest_identity=$(artifact_field "$release_manifest" identity)
[[ "$manifest_identity" == adhoc ]] || artifact_die "Release manifest signing identity mismatch."
for component in app helper; do
  if [[ "$component" == app ]]; then
    binary="$app/Contents/MacOS/WirePin"
    signed_code="$app"
  else
    binary="$app/$helper_relative"
    signed_code="$binary"
  fi
  if ! /usr/bin/codesign --display --verbose=4 "$signed_code" 2>&1 |
    /usr/bin/grep -x 'Signature=adhoc' >/dev/null; then
    artifact_die "Release manifest signing identity mismatch: $signed_code"
  fi
  expected_hash=$(artifact_field "$release_manifest" "${component}_sha256")
  actual_hash=$(artifact_hash "$binary")
  [[ "$expected_hash" =~ ^[0-9a-f]{64}$ && "$expected_hash" == "$actual_hash" ]] || artifact_die "Release manifest hash mismatch: $binary"
  expected_architectures=$(artifact_field "$release_manifest" "${component}_architectures")
  actual_architectures=$(artifact_architectures "$binary")
  [[ "$expected_architectures" == "$actual_architectures" ]] || artifact_die "Release manifest architecture mismatch: $binary"
  expected_requirement=$(artifact_field "$release_manifest" "${component}_requirement")
  actual_requirement=$(artifact_requirement "$signed_code")
  [[ "$expected_requirement" == "$actual_requirement" ]] || artifact_die "Release manifest identity mismatch: $signed_code"
done
readonly version build_number
readonly artifact_name="WirePin-$version-$build_number"
readonly output_dir="$project_root/build/dist"
[[ ! -L "$output_dir" ]] || artifact_die "DMG output directory must not be a symlink."
task_work=""
mounted=false
cleanup() {
  local task_status=$?
  trap - EXIT
  if [[ "$mounted" == true ]]; then
    if ! /usr/bin/hdiutil detach "$mountpoint" >/dev/null; then
      echo "Unable to detach DMG; preserving temporary files at $task_work" >&2
      [[ "$task_status" -ne 0 ]] || task_status=1
      exit "$task_status"
    fi
  fi
  if [[ -n "$task_work" ]]; then
    /bin/rm -rf "$task_work" || task_status=1
  fi
  exit "$task_status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
task_work=$(/usr/bin/mktemp -d "$project_root/build/.dmg.XXXXXX")
readonly stage="$task_work/content"
readonly mountpoint="$task_work/verify"
readonly staged_dist="$task_work/output"
readonly temporary_dmg="$task_work/$artifact_name.dmg"
readonly writable_dmg="$task_work/layout.dmg"
readonly iconset="$task_work/AppIcon.iconset"
readonly icon="$task_work/AppIcon.icns"
/bin/mkdir -p "$stage/.background" "$mountpoint" "$staged_dist"
if [[ -d "$output_dir" ]]; then
  /usr/bin/ditto "$output_dir" "$staged_dist"
fi
/usr/bin/ditto "$app" "$stage/WirePin.app"
/bin/ln -s /Applications "$stage/Applications"
/usr/bin/swift "$project_root/scripts/release/export-app-icon.swift" "$app" "$iconset"
/usr/bin/iconutil --convert icns --output "$icon" "$iconset"
/usr/bin/swift "$project_root/scripts/release/render-dmg-background.swift" "$icon" "$stage/.background/installer.png" "$version"

if [[ "$mount_layout" == true ]]; then
  /usr/bin/hdiutil create -volname "隧舟 WirePin" -fs HFS+ -format UDRW \
    -srcfolder "$stage" "$writable_dmg"
  # Register cleanup before attach: interruption can arrive after the mount
  # succeeds but before the next shell command runs.
  mounted=true
  /usr/bin/hdiutil attach -readwrite -nobrowse -mountpoint "$mountpoint" "$writable_dmg" >/dev/null
  /usr/bin/osascript "$project_root/scripts/release/configure-dmg.applescript" "$mountpoint"
  /usr/bin/install -m 0644 "$icon" "$mountpoint/.VolumeIcon.icns"
  /usr/bin/xcrun SetFile -a C "$mountpoint"
  /usr/bin/cmp "$icon" "$mountpoint/.VolumeIcon.icns"
  [[ -s "$mountpoint/.DS_Store" ]] || { echo "Finder layout was not saved." >&2; exit 1; }
  /usr/bin/hdiutil detach "$mountpoint" >/dev/null
  mounted=false
  /usr/bin/hdiutil convert "$writable_dmg" -format UDZO -imagekey zlib-level=9 -o "$temporary_dmg"
  /usr/bin/hdiutil verify "$temporary_dmg"
  mounted=true
  /usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mountpoint" "$temporary_dmg" >/dev/null
  /usr/bin/codesign --verify --deep --strict "$mountpoint/WirePin.app"
  /usr/bin/codesign --verify --strict "$mountpoint/WirePin.app/$helper_relative"
  /usr/bin/cmp "$app/Contents/MacOS/WirePin" "$mountpoint/WirePin.app/Contents/MacOS/WirePin"
  /usr/bin/cmp "$app/$helper_relative" "$mountpoint/WirePin.app/$helper_relative"
  [[ "$(/usr/bin/readlink "$mountpoint/Applications")" == /Applications ]] || { echo "Invalid Applications shortcut." >&2; exit 1; }
  /usr/bin/cmp "$icon" "$mountpoint/.VolumeIcon.icns"
  [[ "$(/usr/bin/xcrun GetFileInfo -aC "$mountpoint")" == 1 ]] || { echo "The volume custom icon flag is missing." >&2; exit 1; }
  [[ -s "$mountpoint/.DS_Store" ]] || { echo "The final Finder layout is missing." >&2; exit 1; }
  /usr/bin/cmp "$stage/.background/installer.png" "$mountpoint/.background/installer.png"
  /usr/bin/hdiutil detach "$mountpoint" >/dev/null
  mounted=false
else
  # Some managed macOS sessions cannot attach disk images. Keep this an
  # explicit mode: checksum and staged signatures are verified, while Finder
  # layout and mounted content checks remain part of the default workflow.
  /usr/bin/codesign --verify --deep --strict "$stage/WirePin.app"
  /usr/bin/codesign --verify --strict "$stage/WirePin.app/$helper_relative"
  /usr/bin/cmp "$app/Contents/MacOS/WirePin" "$stage/WirePin.app/Contents/MacOS/WirePin"
  /usr/bin/cmp "$app/$helper_relative" "$stage/WirePin.app/$helper_relative"
  [[ "$(/usr/bin/readlink "$stage/Applications")" == /Applications ]] || artifact_die "Invalid Applications shortcut."
  /usr/bin/hdiutil create -volname "隧舟 WirePin" -fs HFS+ -format UDZO \
    -imagekey zlib-level=9 -srcfolder "$stage" "$temporary_dmg"
  /usr/bin/hdiutil verify "$temporary_dmg"
fi

/bin/mv -f "$temporary_dmg" "$staged_dist/$artifact_name.dmg"
/usr/bin/swift "$project_root/scripts/release/set-dmg-icon.swift" "$icon" "$staged_dist/$artifact_name.dmg"
(
  cd "$staged_dist"
  /usr/bin/shasum -a 256 "$artifact_name.dmg" > "$artifact_name.dmg.sha256"
  /usr/bin/shasum -a 256 -c "$artifact_name.dmg.sha256"
)
dmg_hash=$(artifact_hash "$staged_dist/$artifact_name.dmg")
{
  /bin/cat "$release_manifest"
  echo "dmg=$artifact_name.dmg"
  if [[ "$mount_layout" == true ]]; then
    echo 'dmg_verification=mounted-content-and-finder-layout'
  else
    echo 'dmg_verification=checksum-and-staged-signatures'
  fi
  echo "dmg_sha256=$dmg_hash"
} > "$staged_dist/$artifact_name.manifest.txt"
artifact_publish "$project_root" "$staged_dist" "$output_dir"
echo "Verified DMG: $output_dir/$artifact_name.dmg"
echo "SHA-256: $output_dir/$artifact_name.dmg.sha256"
echo "Manifest: $output_dir/$artifact_name.manifest.txt"
