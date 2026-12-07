#!@busybox@/bin/sh
# ::shutdown: entry of /etc/inittab. busybox init only syncs and unmounts by
# itself when there is no inittab, so this does it.
export PATH=@busybox@/bin
d=${0%/*}
echo "[init] stopping services"
sv -w 5 force-shutdown /run/service/* 2> /dev/null

# stop hooks of the oneshots, reverse order: <name> <script>
if [ -r "$d/oneshot-stops" ]; then
    while read -r name script; do
        [ -n "$name" ] || continue
        echo "[init] stop $name"
        "$script" < /dev/null || echo "[init] stop $name failed ($?)"
    done < "$d/oneshot-stops"
fi

# Everything else still running (runsvdir, gettys, ...) goes now, so that nothing holds
# a file system or restarts a service. PID 1 and this script are spared: init handles
# SIGTERM as "reboot".
kill -HUP $(pidof runsvdir) 2> /dev/null
kill_all() {
    for p in /proc/[0-9]*; do
        p=${p#/proc/}
        case $p in 1 | $$) continue ;; esac
        [ -s "/proc/$p/cmdline" ] && kill "-$1" "$p" 2> /dev/null
    done
}
kill_all TERM
sleep 1
kill_all KILL

echo "[init] unmounting"
swapoff -a 2> /dev/null
sync
# real file systems and bind mounts, newest first; the pseudo file systems stay
list=
while read -r dev mp type rest; do
    case $type in
        ext2 | ext3 | ext4 | vfat | squashfs | f2fs | btrfs | xfs | erofs | ubifs | jffs2 | overlay)
            # the store holds this script and the busybox that runs it: it stays
            case $mp in / | /nix/store) ;; *) list="$mp $list" ;; esac ;;
    esac
done < /proc/mounts
for mp in $list; do umount "$mp" 2> /dev/null || umount -l "$mp" 2> /dev/null; done
mount -o remount,ro / 2> /dev/null
sync
exit 0
