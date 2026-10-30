#!/bin/bash
set -euo pipefail

root="$1"
resource="$2"
git=(/usr/bin/git --no-optional-locks -C "$root" --git-dir=.git --work-tree=.)
revision=''
if [[ -e "$root/.git" ]] &&
    hash="$("${git[@]}" rev-parse --short=7 --verify 'HEAD^{commit}')" &&
    changes="$("${git[@]}" status --porcelain=v1 --untracked-files=normal --ignore-submodules=none)"; then
    revision="$hash"
    if [[ -n "$changes" ]]; then revision+='-dev'; fi
fi

if cmp -s "$resource" <(printf '%s\n' "$revision"); then exit 0; fi
mkdir -p "$(dirname "$resource")"
temporary="$(mktemp "${resource}.XXXXXX")"
trap 'rm -f "$temporary"' EXIT
printf '%s\n' "$revision" > "$temporary"
mv -f "$temporary" "$resource"
