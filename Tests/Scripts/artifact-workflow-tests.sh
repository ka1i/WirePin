#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-only
set -euo pipefail
project_root="$(cd "$(dirname "$0")/../.." && pwd)"
task_work=""
owned_pid=""
cleanup() {
  local task_status=$?
  trap - EXIT
  if [[ -n "$owned_pid" ]]; then
    kill -TERM "$owned_pid" 2>/dev/null || true
    wait "$owned_pid" 2>/dev/null || true
  fi
  [[ -z "$task_work" ]] || /bin/rm -rf "$task_work"
  exit "$task_status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
task_work=$(/usr/bin/mktemp -d /tmp/wirepin-artifact-tests.XXXXXX)
# --skip-build must consume an existing Release and never start a build.
/bin/mkdir -p "$task_work/project/scripts"
/bin/cp -R "$project_root/scripts/." "$task_work/project/scripts/"
set +e
/bin/bash "$task_work/project/scripts/package-dmg.sh" --skip-build > "$task_work/missing-release.log" 2>&1
missing_status=$?
set -e
if [[ "$missing_status" != 1 ]] || ! /usr/bin/grep -q 'Run scripts/build-release.sh first.' "$task_work/missing-release.log"; then
  /bin/cat "$task_work/missing-release.log" >&2
  echo 'Missing Release must be reported without invoking a build.' >&2
  exit 1
fi
source "$project_root/scripts/release/artifact-support.sh"
# The outer command substitution must fail even though Bash clears errexit
# inside it. A missing binary must never produce successful empty metadata.
if /bin/bash -c 'set -euo pipefail; source "$1"; architectures=$(artifact_architectures "$2"); touch "$3"' \
  _ "$project_root/scripts/release/artifact-support.sh" "$task_work/missing-binary" \
  "$task_work/continued-after-failure" > "$task_work/architecture-error" 2>&1; then
  artifact_die "Architecture inspection accepted a missing binary."
fi
[[ ! -e "$task_work/continued-after-failure" ]]
readonly tool="$task_work/artifact-tools"
readonly lock="$task_work/artifacts.lock"
/usr/bin/swiftc "$project_root/scripts/release/artifact-tools.swift" -o "$tool"
/usr/bin/codesign --force --sign - "$tool"
requirement=$(artifact_requirement "$tool")
[[ "$requirement" == cdhash* ]] || artifact_die "Real codesign requirement was not parsed."

# New publication and complete replacement, including paths with spaces.
/bin/mkdir -p "$task_work/new set"
echo first > "$task_work/new set/app"
"$tool" lock "$lock" "$tool" publish "$lock" "$task_work/new set" "$task_work/release set"
[[ "$(cat "$task_work/release set/app")" == first ]]
/bin/mkdir -p "$task_work/replacement"
echo second > "$task_work/replacement/app"
echo metadata > "$task_work/replacement/manifest"
"$tool" lock "$lock" "$tool" publish "$lock" "$task_work/replacement" "$task_work/release set"
[[ "$(cat "$task_work/release set/app")" == second && -f "$task_work/release set/manifest" ]]
[[ "$(cat "$task_work/replacement/app")" == first && ! -e "$task_work/replacement/manifest" ]]

# Failed publication preserves both the previous destination and staging.
echo original > "$task_work/invalid-destination"
if "$tool" lock "$lock" "$tool" publish "$lock" "$task_work/replacement" "$task_work/invalid-destination" 2>"$task_work/error"; then
  artifact_die "Invalid publication unexpectedly succeeded."
fi
[[ "$(cat "$task_work/invalid-destination")" == original && -f "$task_work/replacement/app" ]]
if "$tool" publish "$lock" "$task_work/replacement" "$task_work/release set" 2>"$task_work/error"; then
  artifact_die "Publication without a lock unexpectedly succeeded."
fi

# The child inherits the same lock; independent writers are rejected.
"$tool" lock "$lock" "$tool" lock "$lock" /bin/bash -c 'printf nested' > "$task_work/nested"
[[ "$(cat "$task_work/nested")" == nested ]]
/usr/bin/mkfifo "$task_work/wait.fifo"
"$tool" lock "$lock" /bin/bash -c 'echo ready > "$1"; read -r unused < "$2"' _ "$task_work/ready" "$task_work/wait.fifo" &
owned_pid=$!
# Opening the FIFO blocks after readiness; no timeout or unrelated process is killed.
for attempt in {1..100}; do
  [[ ! -f "$task_work/ready" ]] || break
  /bin/sleep 0.02
done
[[ -f "$task_work/ready" ]] || artifact_die "Lock owner did not start."
if "$tool" lock "$lock" /usr/bin/touch "$task_work/concurrent-marker" 2>"$task_work/error"; then
  artifact_die "Concurrent workflow unexpectedly succeeded."
fi
[[ ! -e "$task_work/concurrent-marker" ]]
kill -TERM "$owned_pid"
wait "$owned_pid" 2>/dev/null || true
owned_pid=""
"$tool" lock "$lock" /usr/bin/touch "$task_work/released-marker"
[[ -f "$task_work/released-marker" ]]

# Missing or duplicate fields must fail; opaque requirements retain their value.
printf 'app_sha256=abcdef\napp_requirement=cdhash H"abc" or cdhash H"def"\n' > "$task_work/manifest"
[[ "$(artifact_field "$task_work/manifest" app_sha256)" == abcdef ]]
[[ "$(artifact_field "$task_work/manifest" app_requirement)" == 'cdhash H"abc" or cdhash H"def"' ]]
if artifact_field "$task_work/manifest" absent >/dev/null; then artifact_die "Missing field accepted."; fi
printf 'app_sha256=duplicate\n' >> "$task_work/manifest"
if artifact_field "$task_work/manifest" app_sha256 >/dev/null; then artifact_die "Duplicate field accepted."; fi

echo 'Artifact workflow checks passed: publication, rollback preservation, lock inheritance/rejection/release and metadata parsing.'
