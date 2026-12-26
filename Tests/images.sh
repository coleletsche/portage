#!/bin/bash
set -euo pipefail
tools=.build/ntfs/ntfsprogs
for sector in 512 4096; do
    temp=$(mktemp -d "$PWD/.build/test.XXXXXXXX")
    image="$temp/disk.img"
    mkfile -n 64m "$image"
    "$tools/mkntfs" -FQ -s "$sector" -L Sample "$image" > "$temp/format.log" 2>&1
    .build/Images "$temp" 0
    "$tools/ntfscat" "$image" "/First Copy/Tree/multi.bin" | cmp - "$temp/Tree/multi.bin"
    "$tools/ntfscat" "$image" "/First Copy/Tree/Nested/item-210.txt" | grep -q 'sample 210'
    "$tools/ntfscat" "$image" "/First Copy/Tree/Nested/Travel 2026/résumé 🎒.txt" | grep -q "Hello from Portage"
    "$tools/ntfscat" "$image" "/First Copy/Tree/Nested/multi.bin" | cmp - "$temp/Tree/multi.bin"
    "$tools/ntfscat" "$image" "/First Copy/Tree/Nested/Album/photo.txt" | grep -q 'photo'
    "$tools/ntfscat" "$image" "/résumé 🎒.txt" | grep -q "Hello from Portage"
    for path in /.venv/bin /Project/.venv/bin; do
        "$tools/ntfscat" "$image" "$path/activate" | grep -qx activate
        test "$("$tools/ntfsls" -p "$path" "$image" | grep -vxF -e . -e ..)" = activate
    done
    "$tools/ntfsfix" -n "$image"
    echo "Independent reads and NTFS checks passed for $sector-byte sectors."
    second=$(mktemp -d "$PWD/.build/test.XXXXXXXX")
    flagged="$second/disk.img"
    mkfile -n 64m "$flagged"
    "$tools/mkntfs" -FQ -s "$sector" -L Sample "$flagged" > "$second/format.log" 2>&1
    .build/Flags "$flagged"
    .build/Images "$second" 128
    "$tools/ntfscat" "$flagged" "/First Copy/Tree/multi.bin" | cmp - "$second/Tree/multi.bin"
    "$tools/ntfsfix" -n "$flagged"
    rm -rf -- "$temp" "$second"
done
