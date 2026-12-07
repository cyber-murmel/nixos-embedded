#!@busybox@/bin/sh
# Runs the oneshot services of one stage ("early" or "late") in the order the
# module computed. Started by init as ::sysinit (early) and ::once (late).
# The list is <name> <script> <dependencies|->, one per line. A dependency
# that did not finish successfully (no marker in /run/init/done) skips the
# dependent oneshot; a failure never stops the boot.
export PATH=@busybox@/bin
d=${0%/*}
mkdir -p /run/init/done /run/init/ran
[ -r "$d/oneshots.$1" ] || exit 0
while read -r name script deps; do
    [ -n "$name" ] || continue
    skip=
    if [ "$deps" != - ]; then
        oldifs=$IFS
        IFS=,
        for dep in $deps; do
            [ -e "/run/init/done/$dep" ] || skip=$dep
        done
        IFS=$oldifs
    fi
    if [ -n "$skip" ]; then
        echo "[init] $name skipped ($skip did not complete)"
    else
        echo "[init] $name"
        if "$script" < /dev/null; then
            : > "/run/init/done/$name"
        else
            echo "[init] $name failed ($?)"
        fi
    fi
    : > "/run/init/ran/$name"
done < "$d/oneshots.$1"
exit 0
