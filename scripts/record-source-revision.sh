#!/bin/bash
set -euo pipefail

root="$1"
resource="$2"
git=(/usr/bin/git --no-optional-locks -C "$root" --git-dir=.git --work-tree=.)
revision=''
full_revision=''
if [[ -e "$root/.git" ]] &&
    hash="$("${git[@]}" rev-parse --short=7 --verify 'HEAD^{commit}')" &&
    full_revision="$("${git[@]}" rev-parse --verify 'HEAD^{commit}')" &&
    changes="$("${git[@]}" status --porcelain=v1 --untracked-files=normal --ignore-submodules=none)"; then
    revision="$hash"
    if [[ -n "$changes" ]]; then revision+='-dev'; fi
fi

write_if_changed() {
    local destination="$1" value="$2" temporary
    if cmp -s "$destination" <(printf '%s\n' "$value"); then return; fi
    mkdir -p "$(dirname "$destination")"
    temporary="$(mktemp "${destination}.XXXXXX")"
    printf '%s\n' "$value" > "$temporary"
    mv -f "$temporary" "$destination"
}
write_if_changed "$resource" "$revision"
if [[ $# -ge 3 ]]; then write_if_changed "$3" "$full_revision"; fi
