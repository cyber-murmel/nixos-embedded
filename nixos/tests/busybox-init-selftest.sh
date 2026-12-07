# Body of the `selftest` oneshot (stage late) of nixos/tests/busybox-init.nix. Writes
# `TEST <name> ok|FAIL ...` and `MEAS ...` lines to the serial console, which
# nixos/tests/busybox-init-check.py reads on the host, then powers off.
t() { echo "TEST $*" > /dev/console; }
ok() { t "$1 ok"; }
bad() { t "$1 FAIL $2"; }
meas() { echo "MEAS $*" > /dev/console; }

t "start"
t "pid1-exe $(readlink /proc/1/exe)"
case "$(readlink /proc/1/exe)" in */busybox) ok pid1 ;; *) bad pid1 "not busybox" ;; esac
t "pid1-comm $(cat /proc/1/comm) cmdline $(tr '\0' ' ' < /proc/1/cmdline)"

# oneshot order
if [ "$(cat /run/order)" = "a
b" ]; then ok order; else bad order "$(cat /run/order | tr '\n' ,)"; fi

# a respawn service that exited once is running again
n=0
while [ ! -e /run/crash.restarted ] && [ $n -lt 30 ]; do sleep 1; n=$((n + 1)); done
if [ -e /run/crash.restarted ]; then ok crash-restart; else bad crash-restart "never restarted"; fi
sv status /run/service/crash 2>&1 | while read -r l; do t "sv $l"; done

# syslog ring
logger -t selftest "hi-from-selftest"
sleep 2
if logread | grep -q 'hi-from-selftest'; then ok logread-logger; else bad logread-logger "line missing"; fi
if logread | grep -q 'hello: hello-line'; then ok logread-service; else bad logread-service "service line missing"; fi
logread | tail -n 5 | while read -r l; do t "log $l"; done

# device nodes (mdev.conf) and a normal user using them
modes="$(stat -c '%n=%a' /dev/null /dev/zero /dev/full /dev/urandom /dev/tty /dev/ptmx | tr '\n' ' ')"
t "devmodes $modes"
case "$modes" in
    "/dev/null=666 /dev/zero=666 /dev/full=666 /dev/urandom=444 /dev/tty=666 /dev/ptmx=666 ") ok devmodes ;;
    *) bad devmodes "$modes" ;;
esac
if [ -e /dev/shm/userdev.ok ]; then ok userdev; else bad userdev "non-root user cannot use /dev/null etc"; fi

# preStart of a respawn service sees path and environment
n=0
while [ ! -e /run/prestart-path ] && [ $n -lt 10 ]; do sleep 1; n=$((n + 1)); done
if [ "$(cat /run/prestart-env 2>/dev/null)" = bar ]; then ok prestart-env; else bad prestart-env "$(cat /run/prestart-env 2>&1)"; fi
case "$(cat /run/prestart-path 2>/dev/null)" in *-coreutils-*) ok prestart-path ;; *) bad prestart-path "$(cat /run/prestart-path 2>&1)" ;; esac

# /etc and devices
if grep -q '^root:' /etc/passwd; then ok passwd; else bad passwd "no root"; fi
t "etc-passwd-link $(readlink /etc/passwd)"
ls /dev/disk/by-partlabel 2>&1 | while read -r l; do t "partlabel $l"; done
grep -E ' (/|/nix/store|/run|/tmp) ' /proc/mounts | while read -r l; do t "mount $l"; done
t "hostname $(cat /proc/sys/kernel/hostname)"

# processes
ps | while read -r l; do t "ps $l"; done

# memory measurement
grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|Shmem|Slab|SUnreclaim):' /proc/meminfo | while read -r l; do meas "meminfo $l"; done
free | while read -r l; do meas "free $l"; done

# case specific additions of nixos/tests/busybox-init.nix (the update case)
if [ -r /etc/bbtest-extra.sh ]; then . /etc/bbtest-extra.sh; fi

sync
t "poweroff"
poweroff
sleep 30
