#!@busybox@/bin/sh
# bb-update: A/B updater of busybox-init (nixos/busybox-init.md section 5).
#
#   bb-update check     print the newest version in SHA256SUMS when it is newer than the running
#                       one (IMAGE_VERSION in /etc/os-release), print nothing when up to date
#   bb-update install   write that version to the inactive slot, then run update.activate
#   bb-update slots     print the current and the target slot (for debugging)
#
# Exit status: 0 success (also "nothing to do"), 1 usage or other error, 2 the server or
# SHA256SUMS cannot be read, 3 refused (slot layout, target mounted, no version known),
# 4 hash mismatch (the slot's first MiB is zeroed), 5 write or decompress failed (same wipe),
# 6 the UKI step failed, 7 the activate hook failed, 8 SHA256SUMS has no file matching the image
# pattern. After a successful install the file /run/bb-update.installed holds the new version:
# until the next boot `check` prints nothing and `install` refuses with exit 3 (the new slot is
# already selected, installing again would overwrite it and swap the labels back). Messages go to
# stderr; stdout only carries the answer of `check` and `slots`.
#
# Settings are substituted by nixos/busybox-init.nix (busyboxInit.update.*); the environment
# variable BB_UPDATE_URL overrides the URL and BB_UPDATE_ACTIVATE the activate file (tests,
# one-off installs).
export PATH=@path@:@busybox@/bin
URL=${BB_UPDATE_URL:-@url@}
IMAGE=@image@
BACKEND=@backend@
VERIFY=@verify@
REBOOT=@reboot@
CURRENT_FROM=@currentFrom@
SLOTS="@slots@"
UKI_ENABLE=@ukiEnable@
UKI_PATTERN=@ukiPattern@
ESP=@espMount@
DECOMPRESSOR=@decompressor@
ACTIVATE=${BB_UPDATE_ACTIVATE:-@activate@}
INSTALLED=/run/bb-update.installed
STREAM_TMP=
LOCKED=
HP=
WRITTEN=
WRITE=@write@

msg() { echo "bb-update: $*" >&2; }
die() { c=$1; shift; msg "$*"; exit "$c"; }
. @lib@

cleanup() {
    [ -z "$HP" ] || kill "$HP" 2> /dev/null
    [ -z "$STREAM_TMP" ] || rm -rf "$STREAM_TMP"
    [ -z "$LOCKED" ] || rmdir /run/bb-update.lock 2> /dev/null
}
trap cleanup EXIT
trap 'exit 143' INT TERM HUP

# ---- version and slot logic ------------------------------------------------------

current_version() {
    while IFS== read -r k v; do
        if [ "$k" = IMAGE_VERSION ]; then
            v=${v#\"}
            echo "${v%\"}"
            return
        fi
    done < /etc/os-release
}

# <major>:<minor> of the device node <dev> (follows links)
node_id() {
    [ -b "$1" ] || return 1
    set -- $(stat -L -c '%t %T' "$1") || return 1
    echo "$((0x$1)):$((0x$2))"
}

# <major>:<minor> of the file system mounted at <path>
fs_id() {
    _x=$(stat -c %D "$1") || return 1
    _x=$((0x$_x))
    echo "$(((_x >> 8) & 0xfff)):$(((_x & 0xff) | ((_x >> 12) & 0xfff00)))"
}

# sets CUR_DEV, TARGET_DEV and the ids; returns non-zero after a message when refused
pick_slots() {
    CUR_DEV=
    TARGET_DEV=
    _cur=$(fs_id "$CURRENT_FROM") || { msg "cannot stat $CURRENT_FROM"; return 1; }
    _n=0
    for _s in $SLOTS; do
        _id=$(node_id "$_s") || continue
        _n=$((_n + 1))
        if [ "$_id" = "$_cur" ]; then
            CUR_DEV=$(readlink -f "$_s")
            CUR_ID=$_id
        fi
    done
    [ "$_n" -ge 2 ] || { msg "fewer than two slots exist (update.slots: $SLOTS)"; return 1; }
    [ -n "$CUR_DEV" ] || { msg "$CURRENT_FROM ($_cur) is not on one of the slots: $SLOTS"; return 1; }
    _bootname=$(boot_partname "$CUR_DEV")
    for _s in $SLOTS; do
        _id=$(node_id "$_s") || continue
        [ "$_id" != "$CUR_ID" ] || continue
        _busy=
        while read -r _src _rest; do
            case $_src in /dev/*) [ "$(node_id "$_src")" = "$_id" ] && _busy=1 ;; esac
        done < /proc/mounts
        if [ -n "$_busy" ]; then
            msg "slot $_s is mounted, not using it"
            continue
        fi
        # The kernel's PARTNAME of the running slot is stale by design (the table is written
        # without telling the kernel). A target whose name on disk is that name is the slot
        # that boots next: an update was selected already and waits for the reboot.
        _t=$(readlink -f "$_s")
        if [ -n "$_bootname" ] && [ "$(disk_partname "$_t")" = "$_bootname" ]; then
            msg "$_t carries the name $_bootname on disk, which the running system booted by: a selected update is pending until reboot"
            return 1
        fi
        TARGET_DEV=$_t
        return 0
    done
    msg "no inactive slot that is not mounted"
    return 1
}

# ---- the package -------------------------------------------------------------------

SUMS=
fetch_sums() {
    SUMS=$(wget -qO- "$URL/SHA256SUMS") && [ -n "$SUMS" ] || die 2 "cannot read $URL/SHA256SUMS"
}

# <pattern with @v> <version>
expand() {
    _pre=${1%%@v*}
    _suf=${1#*@v}
    echo "$_pre$2$_suf"
}

# <pattern>: print "<version> <file> <hash>" for each entry of SUMS that matches the pattern
# (the file may carry a compression suffix .zst, .xz or .gz)
matches() {
    _pre=${1%%@v*}
    _suf=${1#*@v}
    echo "$SUMS" | while read -r _h _f; do
        _f=${_f#\*}
        for _ext in .zst .xz .gz ""; do
            case $_f in
                "$_pre"*"$_suf$_ext")
                    _r=${_f#"$_pre"}
                    _v=${_r%"$_suf$_ext"}
                    case $_v in "" | */* | *" "*) ;; *) echo "$_v $_f $_h" ;; esac
                    break
                    ;;
            esac
        done
    done
}

# newest version among the matches: <version> <file> <hash>
newest() {
    matches "$1" | sort -V | tail -n 1
}

# true when $1 is a version strictly newer than $2
is_newer() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]
}

# <file> <expected hash> <writer function>: stream the file into the writer, hash on the way
# Pipeline: wget | tee fifo | decompressor | writer; the fifo feeds sha256sum.
stream() {
    _file=$1 _want=$2 _writer=$3
    _tmp=$(mktemp -d /run/bb-update.XXXXXX) || return 5
    STREAM_TMP=$_tmp
    mkfifo "$_tmp/fifo" || { msg "mkfifo failed"; return 5; }
    WRITTEN=1
    sha256sum < "$_tmp/fifo" > "$_tmp/hash" &
    _hp=$!
    HP=$_hp
    case $_file in
        *.zst) _dec="$DECOMPRESSOR -d -c" ;;
        *.xz) _dec="xz -d -c" ;;
        *.gz) _dec="gzip -d -c" ;;
        *) _dec=cat ;;
    esac
    (wget -qO- "$URL/$_file" || : > "$_tmp/wget.fail") \
        | tee "$_tmp/fifo" \
        | ($_dec || : > "$_tmp/dec.fail") \
        | $_writer
    _wst=$?
    wait "$_hp"
    HP=
    _got=$(cut -d' ' -f1 "$_tmp/hash")
    _fail=0
    if [ -e "$_tmp/wget.fail" ]; then msg "download of $_file failed"; _fail=5; fi
    if [ -e "$_tmp/dec.fail" ]; then msg "decompression of $_file failed"; _fail=5; fi
    if [ "$_wst" != 0 ]; then msg "writing $_file failed ($_wst)"; _fail=5; fi
    if [ "$_fail" = 0 ] && [ "$VERIFY" = 1 ] && [ "$_got" != "$_want" ]; then
        msg "hash mismatch for $_file: got $_got, SHA256SUMS says $_want"
        _fail=4
    fi
    rm -rf "$_tmp"
    STREAM_TMP=
    return $_fail
}

write_image() {
    if [ "$BACKEND" = custom ]; then
        SLOT_DEV=$TARGET_DEV sh "$WRITE"
    else
        dd of="$TARGET_DEV" bs=1M conv=fsync 2> /dev/null
    fi
}

wipe_slot() {
    dd if=/dev/zero of="$TARGET_DEV" bs=1M count=1 conv=fsync 2> /dev/null
    msg "wiped the first MiB of $TARGET_DEV"
}

# plain file output for the UKI: the writer reads stdin
write_uki_tmp() { cat > "$UKI_TMP"; }

install_uki() {
    _ukipat=$UKI_PATTERN
    set -- $(matches "$_ukipat" | grep "^$NEW_VERSION ") || true
    [ -n "$2" ] || { msg "no UKI $(expand "$_ukipat" "$NEW_VERSION") in SHA256SUMS"; return 1; }
    _dir=$ESP/EFI/Linux
    mkdir -p "$_dir" || return 1
    _name=$(expand "$_ukipat" "$NEW_VERSION")
    UKI_TMP=$_dir/$_name.tmp
    stream "$2" "$3" write_uki_tmp || { rm -f "$UKI_TMP"; return 1; }
    sync
    mv "$UKI_TMP" "$_dir/$_name" || return 1
    UKI_NEW=$_dir/$_name
    return 0
}

# Keep exactly the UKI of the running version (the rollback entry, its slot is untouched) and the
# one just installed (NEW_VERSION); delete every other UKI that matches UKI_PATTERN. If the running
# version has no UKI, also keep the newest other one as a fallback.
prune_ukis() {
    _pre=${UKI_PATTERN%%@v*}
    _suf=${UKI_PATTERN#*@v}
    _cur=$(current_version)
    _keepnew=$(expand "$UKI_PATTERN" "$NEW_VERSION")
    _keepcur=$(expand "$UKI_PATTERN" "$_cur")
    _fallback=
    if [ -z "$_cur" ] || [ ! -e "$ESP/EFI/Linux/$_keepcur" ]; then
        _fallback=$(ls "$ESP/EFI/Linux" | while read -r _f; do
            case $_f in "$_pre"*"$_suf") [ "$_f" = "$_keepnew" ] || echo "$_f" ;; esac
        done | sort -V | tail -n 1)
        msg "no UKI for the running version '$_cur', keeping '$_fallback' as fallback"
    fi
    ls "$ESP/EFI/Linux" | while read -r _f; do
        case $_f in "$_pre"*"$_suf") ;; *) continue ;; esac
        [ "$_f" != "$_keepnew" ] && [ "$_f" != "$_keepcur" ] && [ "$_f" != "$_fallback" ] || continue
        rm -f "$ESP/EFI/Linux/$_f"
    done
}

# ---- commands ------------------------------------------------------------------------

cmd_check() {
    [ -n "$URL" ] || die 1 "no update URL (busyboxInit.update.url)"
    cur=$(current_version)
    [ -n "$cur" ] || die 3 "no IMAGE_VERSION in /etc/os-release"
    # a version is already installed and selected: up to date until the reboot
    [ ! -e "$INSTALLED" ] || return 0
    fetch_sums
    set -- $(newest "$IMAGE")
    [ -n "$1" ] || die 8 "no file matching $IMAGE in SHA256SUMS"
    if is_newer "$1" "$cur"; then
        echo "$1"
    fi
    return 0
}

cmd_install() {
    [ -n "$URL" ] || die 1 "no update URL (busyboxInit.update.url)"
    mkdir /run/bb-update.lock 2> /dev/null || die 1 "another bb-update is running (/run/bb-update.lock)"
    LOCKED=1
    OLD_VERSION=$(current_version)
    [ -n "$OLD_VERSION" ] || die 3 "no IMAGE_VERSION in /etc/os-release"
    if [ -e "$INSTALLED" ]; then
        msg "version $(cat "$INSTALLED") is installed and selected: an update is pending until reboot"
        return 3
    fi
    fetch_sums
    set -- $(newest "$IMAGE")
    [ -n "$1" ] || die 8 "no file matching $IMAGE in SHA256SUMS"
    NEW_VERSION=$1 FILE=$2 HASH=$3
    if ! is_newer "$NEW_VERSION" "$OLD_VERSION"; then
        msg "up to date ($OLD_VERSION, newest $NEW_VERSION)"
        return 0
    fi
    pick_slots || return 3
    OLD_DEV=$CUR_DEV
    SLOT_DEV=$TARGET_DEV
    msg "installing $NEW_VERSION from $FILE to $SLOT_DEV (running $OLD_VERSION from $OLD_DEV)"
    stream "$FILE" "$HASH" write_image
    rc=$?
    if [ "$rc" != 0 ]; then
        [ -z "$WRITTEN" ] || wipe_slot
        return "$rc"
    fi
    UKI_NEW=
    if [ "$UKI_ENABLE" = 1 ]; then
        install_uki || die 6 "installing the UKI failed"
    fi
    export SLOT_DEV NEW_VERSION OLD_DEV OLD_VERSION
    # The marker comes first: a hook that failed after it changed the table must not let the
    # next install overwrite the slot that boots next. It is removed again when the table is
    # unchanged. The hook runs with the helpers sourced; sh -e stops it at the first failure.
    _disk=$(part_disk "$SLOT_DEV")
    _before=
    [ -z "$_disk" ] || _before=$(sfdisk --dump "$_disk" 2> /dev/null)
    echo "$NEW_VERSION" > "$INSTALLED"
    if ! sh -e -c '. @lib@; . "$0"' "$ACTIVATE"; then
        [ -z "$UKI_NEW" ] || rm -f "$UKI_NEW"
        _after=
        [ -z "$_disk" ] || _after=$(sfdisk --dump "$_disk" 2> /dev/null)
        if [ "$_before" = "$_after" ]; then
            rm -f "$INSTALLED"
            die 7 "the activate hook failed (the new slot is written but not selected)"
        fi
        die 7 "the activate hook failed after it changed the partition table: an update may be pending until reboot (marker $INSTALLED kept)"
    fi
    [ "$UKI_ENABLE" != 1 ] || prune_ukis
    msg "version $NEW_VERSION installed"
    [ "$REBOOT" = 1 ] && { msg "rebooting"; reboot; }
    return 0
}

cmd_slots() {
    pick_slots || return 3
    echo "current $CUR_DEV"
    echo "target $TARGET_DEV"
}

case $1 in
    check) cmd_check ;;
    install) cmd_install ;;
    slots) cmd_slots ;;
    *) echo "usage: bb-update check|install|slots" >&2; exit 1 ;;
esac
