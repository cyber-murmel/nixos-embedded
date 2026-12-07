# Helpers of bb-update (nixos/busybox-init/update.sh), sourced by it and by the activate hook.
# Needs PATH with busybox and sfdisk.

msg() { echo "bb-update: $*" >&2; }

# <partition device>: print the disk device it belongs to
part_disk() {
    _n=$(readlink -f "$1") || return 1
    _n=${_n##*/}
    _s=$(readlink -f "/sys/class/block/$_n") || return 1
    [ -e "$_s/partition" ] || return 1
    _d=${_s%/*}
    echo "/dev/${_d##*/}"
}

# <partition device>: the name the kernel read at boot (PARTNAME in sysfs; stale after a write
# of the table without telling the kernel)
boot_partname() {
    _n=$(readlink -f "$1") || return 1
    while IFS== read -r _k _v; do
        [ "$_k" = PARTNAME ] && echo "$_v"
    done < "/sys/class/block/${_n##*/}/uevent"
}

# <partition device>: the name in the partition table on disk (empty when not readable)
disk_partname() {
    _n=$(readlink -f "$1") || return 1
    _dk=$(part_disk "$_n") || return 1
    sfdisk --part-label "$_dk" "${_n##*[!0-9]}" 2> /dev/null
}

# <partition device> <name> [<partition device> <name>...]: set the GPT partition names of
# partitions of ONE disk with a single write of the table (sfdisk --dump, edit, write back
# without telling the kernel; the kernel keeps the old names until the next boot, the
# on-disk table is what the boot path reads).
set_names() {
    _disk=
    _sed=
    _devs=
    while [ $# -ge 2 ]; do
        _p=$(readlink -f "$1") || { msg "no such device $1"; return 1; }
        case $2 in
            "" | *'"'* | *' '* | *'
'*) msg "unusable partition name '$2'"; return 1 ;;
        esac
        _dk=$(part_disk "$_p") || { msg "$1 is not a partition"; return 1; }
        [ -z "$_disk" ] || [ "$_disk" = "$_dk" ] || { msg "$1 is on another disk than $_disk"; return 1; }
        _disk=$_dk
        # the name as sed replacement text: escape \, / and &
        _q=$(printf '%s' "$2" | sed -e 's/[\\/&]/\\&/g')
        _sed="$_sed
\\|^$_p :|{
/name=\"/s/name=\"[^\"]*\"/name=\"$_q\"/
/name=\"/!s/\$/, name=\"$_q\"/
}"
        _devs="$_devs $_p=$2"
        shift 2
    done
    [ -n "$_disk" ] || return 1
    _t=$(mktemp -d /run/bb-update-sfdisk.XXXXXX) || return 1
    sfdisk --dump "$_disk" > "$_t/dump" || { rm -rf "$_t"; return 1; }
    printf '%s\n' "$_sed" > "$_t/script.sed"
    sed -f "$_t/script.sed" "$_t/dump" > "$_t/new" || { rm -rf "$_t"; return 1; }
    sfdisk --no-reread --no-tell-kernel --quiet "$_disk" < "$_t/new" || { rm -rf "$_t"; return 1; }
    sync
    sfdisk --dump "$_disk" > "$_t/check" || { rm -rf "$_t"; return 1; }
    for _e in $_devs; do
        grep "^${_e%%=*} :" "$_t/check" | grep -qF "name=\"${_e#*=}\"" || {
            msg "label of ${_e%%=*} is not ${_e#*=} after the write"
            rm -rf "$_t"
            return 1
        }
    done
    rm -rf "$_t"
}

# <partition device> <label>
relabel() { set_names "$1" "$2"; }

# <device A> <device B>: exchange the GPT names of two partitions of the same disk in one write
swap_labels() {
    _a=$(readlink -f "$1") && _b=$(readlink -f "$2") || return 1
    _ln=$(sfdisk --part-label "$(part_disk "$_a")" "${_a##*[!0-9]}" 2> /dev/null) || return 1
    _lb=$(sfdisk --part-label "$(part_disk "$_b")" "${_b##*[!0-9]}" 2> /dev/null) || return 1
    set_names "$_a" "$_lb" "$_b" "$_ln"
}

