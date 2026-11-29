# SPDX-License-Identifier: AGPL-3.0-only
# Shared by the Release and DMG entry points. Source after set -euo pipefail.
artifact_die() {
  echo "$*" >&2
  exit 1
}

artifact_lock() {
  local task_root="$1" entry_point="$2"
  shift 2
  /bin/mkdir -p "$task_root/build"
  if [[ -z "${WIREPIN_ARTIFACT_LOCK_FD:-}" ]]; then
    exec /usr/bin/swift "$task_root/scripts/release/artifact-tools.swift" lock \
      "$task_root/build/.artifacts.lock" /bin/bash "$entry_point" "$@"
  fi
  /usr/bin/swift "$task_root/scripts/release/artifact-tools.swift" verify-lock "$task_root/build/.artifacts.lock"
}

artifact_field() {
  /usr/bin/awk -v key="$2" '
    index($0, key "=") == 1 { count++; value = substr($0, length(key) + 2) }
    END {
      if (count != 1 || value == "") {
        printf "Missing, empty or duplicate manifest field: %s\n", key > "/dev/stderr"
        exit 1
      }
      print value
    }
  ' "$1"
}

artifact_hash() {
  /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{ print $1 }'
}

artifact_requirement() {
  /usr/bin/codesign -d -r- "$1" 2>&1 | /usr/bin/awk '
    /^(# )?designated => / { sub(/^(# )?designated => /, ""); value = $0; count++ }
    END { if (count != 1 || value == "") exit 1; print value }
  '
}

artifact_architectures() {
  /usr/bin/lipo -archs "$1"
}

artifact_publish() {
  local task_root="$1" staging="$2" destination="$3"
  /usr/bin/swift "$task_root/scripts/release/artifact-tools.swift" publish \
    "$task_root/build/.artifacts.lock" "$staging" "$destination"
}
