#!@busybox@/bin/sh
# Stage 2 of busybox-init: runs as PID 1 from $systemConfig/init, prepares
# the system without systemd, perl or bash and ends in `busybox init`.
# Written for busybox ash; no bashisms.

systemConfig=@systemConfig@
bi=$systemConfig/busybox-init
export PATH=@busybox@/bin
export HOME=/root

hostname='@hostname@'
hotplug=@hotplug@
diskLinks=@diskLinks@
emergencyShell=@emergencyShell@
etcTmpfs=@etcTmpfs@
mountTimeout=@mountTimeout@
tmpSize='@tmpSize@'
runMaxKiB=@runMaxKiB@
mdevSh=@mdevSh@
espMount='@espMount@'
nixStoreMountOpts='@nixStoreMountOpts@'

msg() { echo "[init] $*"; }

# A failed essential step: a shell on the console (when allowed), then go on.
emergency() {
    msg "ERROR: $*"
    if [ "$emergencyShell" = 1 ]; then
        msg "emergency shell, exit it to continue the boot"
        # stdin may be a file the caller is reading (the mounts list)
        if [ -c /dev/console ]; then
            </dev/console >/dev/console 2>&1 sh
        else
            sh
        fi
    fi
}

# --- 1. pseudo file systems, skipped when the initrd or the kernel did them

mkdir -p /proc /sys /dev /run
[ -e /proc/1 ] || mount -t proc proc /proc
mountpoint -q /sys || mount -t sysfs sysfs /sys
mountpoint -q /dev || mount -t devtmpfs devtmpfs /dev
if ! mountpoint -q /run; then
    run_kib=4096
    while read -r key val unit; do
        if [ "$key" = "MemTotal:" ]; then
            run_kib=$((val / 4))
            [ "$run_kib" -gt "$runMaxKiB" ] && run_kib=$runMaxKiB
        fi
    done < /proc/meminfo
    mount -t tmpfs -o "mode=0755,nosuid,nodev,size=${run_kib}k" tmpfs /run
fi
[ -c /dev/console ] && exec < /dev/console > /dev/console 2>&1

msg "booting system configuration $systemConfig"
[ -c /dev/kmsg ] && echo "booting system configuration $systemConfig" > /dev/kmsg

mkdir -p /dev/pts /dev/shm
mountpoint -q /dev/pts || mount -t devpts -o mode=0620,ptmxmode=0666 devpts /dev/pts
mountpoint -q /dev/shm || mount -t tmpfs -o mode=1777,nosuid,nodev tmpfs /dev/shm

mkdir -p /run/init/done /run/init/ran /run/service /run/supervise
ln -sfn "$systemConfig" /run/current-system
[ -e /run/booted-system ] || ln -sfn "$systemConfig" /run/booted-system

# Kernel modules and firmware live in the system closure.
if [ -d "$systemConfig/kernel-modules/lib/modules" ]; then
    mkdir -p /lib
    if [ -L /lib/modules ] || [ ! -e /lib/modules ]; then
        ln -sfn "$systemConfig/kernel-modules/lib/modules" /lib/modules
    fi
    # (a kernel without module support has no such file; the redirection error would not be
    # silenced by 2>/dev/null, which comes after it)
    [ -e /proc/sys/kernel/modprobe ] && echo "@busybox@/bin/modprobe" > /proc/sys/kernel/modprobe
fi
if [ -e "$systemConfig/firmware" ] && [ -w /sys/module/firmware_class/parameters/path ]; then
    echo -n "$systemConfig/firmware" > /sys/module/firmware_class/parameters/path
fi

# The kernel mounts the root ro unless the command line says rw; fstab wins.
want_ro=0
while read -r dev mp type opts flags; do
    if [ "$mp" = / ]; then
        case ",$opts," in *,ro,*) want_ro=1 ;; esac
    fi
done < "$bi/mounts"
if [ "$want_ro" = 0 ]; then
    mount -o remount,rw / || msg "cannot remount / read-write"
fi

# --- 2. block device links, then the mounts

# Kernel modules (boot.kernelModules) first: block and file system drivers may be among them.
[ -s "$bi/modules" ] && while read -r m; do
    modprobe -q "$m" || msg "could not load module $m"
done < "$bi/modules"

# /etc is not populated yet: mdev needs its rules (device modes) right now.
mkdir -p /etc
if [ -L /etc/mdev.conf ] || [ ! -e /etc/mdev.conf ]; then
    ln -sfn "$systemConfig/etc/mdev.conf" /etc/mdev.conf
fi
mkdir -p /dev/mqueue
mountpoint -q /dev/mqueue || mount -t mqueue mqueue /dev/mqueue 2>/dev/null
if [ "$hotplug" = 1 ]; then mdev -s; fi
[ "$diskLinks" = 1 ] && "$mdevSh" scan

wait_dev() {
    dev=$1
    t=0
    case $dev in /dev/*) ;; *) return 0 ;; esac
    while [ ! -e "$dev" ] && [ "$t" -lt "$mountTimeout" ]; do
        sleep 1
        t=$((t + 1))
        [ "$diskLinks" = 1 ] && "$mdevSh" scan
    done
    [ -e "$dev" ]
}

# <device> <mountpoint> <fstype> <options|-> <flags|->, parents first.
# Mount points that already exist as mounts are the work of the kernel or the
# initrd and are skipped.
while read -r dev mp type opts flags; do
    case $dev in '' | '#'*) continue ;; esac
    mountpoint -q "$mp" && continue
    case ",$flags," in *,noauto,*) continue ;; esac
    [ "$opts" = - ] && opts=defaults
    if ! wait_dev "$dev"; then
        case ",$flags," in
            *,nofail,*) msg "$dev not present, skipping $mp"; continue ;;
            *) emergency "device $dev for $mp not present"; continue ;;
        esac
    fi
    mkdir -p "$mp"
    case ",$opts," in
        *,bind,* | *,rbind,*) mount -o "$opts" "$dev" "$mp" ;;
        *) mount -t "$type" -o "$opts" "$dev" "$mp" ;;
    esac
    if [ $? != 0 ]; then
        case ",$flags," in
            *,nofail,*) msg "mounting $mp failed (nofail)" ;;
            *) emergency "mounting $dev on $mp failed" ;;
        esac
    fi
done < "$bi/mounts"

# Mount options of the store (boot.nixStoreMountOpts), applied by a bind mount
# only when something is missing, as the NixOS stage 2 does.
current=
while read -r dev mp type opts rest; do
    [ "$mp" = /nix/store ] && current=$opts
done < /proc/mounts
missing=
for o in $nixStoreMountOpts; do
    case ",$current," in *",$o,"*) ;; *) missing="$missing,$o" ;; esac
done
if [ -n "$missing" ]; then
    mount --bind /nix/store /nix/store &&
        mount -o "remount,bind$missing" /nix/store ||
        msg "could not apply $nixStoreMountOpts to /nix/store"
fi

# /tmp
if [ -n "$tmpSize" ] && ! mountpoint -q /tmp; then
    mkdir -p /tmp
    mount -t tmpfs -o "mode=1777,nosuid,nodev,size=$tmpSize" tmpfs /tmp
fi

# Swap: <priority|-> <device>
while read -r prio dev; do
    case $prio in '' | '#'*) continue ;; esac
    wait_dev "$dev" || { msg "swap device $dev not present"; continue; }
    if [ "$prio" = - ]; then swapon "$dev"; else swapon -p "$prio" "$dev"; fi
done < "$bi/swap"

# --- 3. board specific early commands

[ -s "$bi/early.sh" ] && sh "$bi/early.sh"

# --- 4. /etc: symlinks into /etc/static, copies for the entries with a mode

mkdir -p /etc
if [ "$etcTmpfs" = 1 ] && ! mountpoint -q /etc; then
    mount -t tmpfs -o mode=0755 tmpfs /etc
fi
clean=/etc/.busybox-init-clean
if [ -f "$clean" ]; then
    while read -r kind t; do
        case $kind in
            link)
                case $(readlink "/etc/$t") in
                    /etc/static/* | /nix/store/*) rm -f "/etc/$t" ;;
                esac
                ;;
            copy) rm -f "/etc/$t" ;;
        esac
    done < "$clean"
fi
: > "$clean"
ln -sfn "$systemConfig/etc" /etc/static

etc_entry() {
    kind=$1 t=$2
    case $t in */*) mkdir -p "/etc/${t%/*}" ;; esac
    if [ -d "/etc/$t" ] && [ ! -L "/etc/$t" ]; then
        rmdir "/etc/$t" 2>/dev/null || { msg "/etc/$t is a directory, not replaced"; return 1; }
    fi
    if [ -e "/etc/$t" ] && [ ! -L "/etc/$t" ]; then msg "replacing /etc/$t"; fi
    echo "$kind $t" >> "$clean"
}
etc_apply() {
    while read -r kind t a b c; do
        case $kind in
            link)
                etc_entry link "$t" || continue
                ln -sfn "/etc/static/$t" "/etc/$t"
                ;;
            direct)
                etc_entry link "$t" || continue
                ln -sfn "$a" "/etc/$t"
                ;;
            copy)
                etc_entry copy "$t" || continue
                rm -f "/etc/$t"
                cp -L "/etc/static/$t" "/etc/$t" || continue
                chmod "$a" "/etc/$t"
                b=${b#+}
                c=${c#+}
                chown "$b:$c" "/etc/$t"
                ;;
        esac
    done
}
# Users and groups first, so that names resolve for the other entries.
grep -E '^copy (passwd|group|shadow) ' "$bi/etc.manifest" | etc_apply
grep -v -E '^copy (passwd|group|shadow) ' "$bi/etc.manifest" | etc_apply

[ -e /etc/mtab ] || [ -L /etc/mtab ] || ln -s /proc/mounts /etc/mtab
[ -e /etc/resolv.conf ] || [ -L /etc/resolv.conf ] || ln -s /run/resolv.conf /etc/resolv.conf

# NixOS conventions that scripts and shebangs rely on.
mkdir -p /bin /usr/bin
ln -sfn @busybox@/bin/sh /bin/sh
ln -sfn @busybox@/bin/env /usr/bin/env
mkdir -p /var
if [ ! -L /var/run ]; then
    rmdir /var/run 2>/dev/null
    [ -e /var/run ] || ln -s /run /var/run
fi

# --- 5. host name, loopback, hotplug, directories, modules, sysctl

[ -n "$hostname" ] && echo "$hostname" > /proc/sys/kernel/hostname
ip link set lo up 2>/dev/null || ifconfig lo 127.0.0.1 up
[ "$hotplug" = 1 ] && [ -w /proc/sys/kernel/hotplug ] && echo "@busybox@/bin/mdev" > /proc/sys/kernel/hotplug

# <path> <mode> <user> <group>
while read -r path mode user group; do
    case $path in '' | '#'*) continue ;; esac
    mkdir -p "$path"
    chmod "$mode" "$path"
    chown "$user:$group" "$path"
done < "$bi/dirs"

[ -s "$bi/sysctl" ] && sysctl -q -e -p "$bi/sysctl" > /dev/null

# --- 6. services

for d in "$bi"/services/*; do
    [ -d "$d" ] || continue
    n=${d##*/}
    # the supervise symlinks of the (read only) service dirs point here
    mkdir -p "/run/supervise/$n" "/run/supervise/$n.log"
    ln -sfn "$d" "/run/service/$n"
done

[ -s "$bi/post.sh" ] && sh "$bi/post.sh"

msg "starting init"
exec @busybox@/bin/busybox init
