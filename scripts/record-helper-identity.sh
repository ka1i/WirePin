#!/bin/bash
set -euo pipefail
export LC_ALL=C

helper="$1"
source="$2"
/usr/bin/codesign --verify --strict -R='identifier "com.ixayda.WirePin.helper"' "$helper"
signature="$(/usr/bin/codesign --display --verbose=4 "$helper" 2>&1)"
cdhash="$(/usr/bin/sed -n 's/^CDHash=//p' <<< "$signature")"
if [[ ! "$cdhash" =~ ^[0-9a-f]{40}$ ]]; then
    echo 'Cannot read the signed helper identity.' >&2
    exit 1
fi
declaration=$'enum BuiltHelperIdentity {\n    static let cdhash = '"\"$cdhash\""$'\n}'
if /usr/bin/cmp -s "$source" <(printf '%s\n' "$declaration"); then exit 0; fi
printf '%s\n' "$declaration" > "$source"
