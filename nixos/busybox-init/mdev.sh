#!@busybox@/bin/sh
# Block device links for busybox-init: /dev/disk/by-partlabel, by-label and
# by-uuid. Called by mdev (hotplug, env ACTION and MDEV) and by init.sh as
# `mdev.sh scan` for the devices that exist at boot.
export PATH=@busybox@/bin

link() { # <kind> <name> <device>
    case $2 in '' | */*) return ;; esac
    mkdir -p "/dev/disk/by-$1"
    ln -sfn "../../$3" "/dev/disk/by-$1/$2"
}

add() {
    name=$1
    sys=/sys/class/block/$name
    [ -e "$sys/uevent" ] || return
    partname=
    while IFS== read -r k v; do
        [ "$k" = PARTNAME ] && partname=$v
    done < "$sys/uevent"
    link partlabel "$partname" "$name"
    case $name in loop* | ram* | zram*) return ;; esac
    [ -b "/dev/$name" ] || return
    out=$(blkid "/dev/$name" 2>/dev/null)
    case $out in
        *' LABEL="'*)
            l=${out#*' LABEL="'}
            link label "${l%%'"'*}" "$name"
            ;;
    esac
    case $out in
        *' UUID="'*)
            u=${out#*' UUID="'}
            link uuid "${u%%'"'*}" "$name"
            ;;
    esac
}

remove() {
    for l in /dev/disk/by-*/*; do
        [ -L "$l" ] || continue
        [ "$(readlink "$l")" = "../../$1" ] && rm -f "$l"
    done
}

if [ "$1" = scan ]; then
    for s in /sys/class/block/*; do
        [ -e "$s" ] && add "${s##*/}"
    done
    exit 0
fi

case $ACTION in
    add) add "$MDEV" ;;
    remove) remove "$MDEV" ;;
esac
exit 0
