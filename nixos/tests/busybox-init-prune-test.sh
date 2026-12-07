#!/bin/sh
# Unit test of prune_ukis (nixos/busybox-init/update.sh) against a temp ESP with fake files.
# Usage: sh busybox-init-prune-test.sh [path to update.sh]   (needs no root, no QEMU)
here=$(cd "$(dirname "$0")" && pwd)
SRC=${1:-$here/../busybox-init/update.sh}
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0

# load the functions under test without running the script
for fn in expand prune_ukis; do
    sed -n "/^$fn() {/,/^}/p" "$SRC"
done > "$tmp/fns.sh"
msg() { echo "msg: $*" >&2; }
. "$tmp/fns.sh"
UKI_PATTERN=bbos_@v.efi
ESP=$tmp/esp

# <running> <new> <present versions> <expected remaining>
case_() {
    mkdir -p "$ESP/EFI/Linux"
    find "$ESP/EFI/Linux" -type f -delete
    CUR=$1 NEW=$2
    for v in $3; do : > "$ESP/EFI/Linux/bbos_$v.efi"; done
    : > "$ESP/EFI/Linux/other.efi"
    current_version() { echo "$CUR"; }
    NEW_VERSION=$NEW
    prune_ukis 2> /dev/null
    got=$(cd "$ESP/EFI/Linux" && ls | grep -v '^other.efi$' | sed 's/^bbos_//;s/\.efi$//' | tr '\n' ' ')
    if [ "$got" = "$4 " ] && [ -e "$ESP/EFI/Linux/other.efi" ]; then echo "ok: running $1 new $2"
    else echo "FAIL: running $1 new $2: got '$got', want '$4'"; fails=$((fails + 1)); fi
}

case_ 1 2 "1 2" "1 2"
case_ 2 3 "1 2 3" "2 3"
case_ 1 3 "1 2 3" "1 3"          # rollback to 1, v2 in the other slot, install 3: the bug
case_ 1 3 "1 2 3 10" "1 3"
case_ 9 3 "1 2 3 10" "10 3"       # two digits: sort -V picks 10, not 3
case_ 9 3 "1 2 3" "2 3"          # running UKI missing: new + newest other
case_ "" 3 "1 2 3" "2 3"
[ "$fails" = 0 ] || exit 1
