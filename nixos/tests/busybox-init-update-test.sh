# /etc/bbtest-extra.sh of the update case of nixos/tests/busybox-init.nix, sourced at the end of
# the selftest (see busybox-init-selftest.sh, which provides t, ok, bad). The same text runs in
# both boots; the version in /etc/os-release tells them apart.
BBU=/run/current-system/sw/bin/bb-update
SFD=@sfdisk@
labels() { echo "$($SFD --part-label /dev/vda 1) $($SFD --part-label /dev/vda 2)"; }
v=$(while IFS== read -r k x; do [ "$k" = IMAGE_VERSION ] && { x=${x#\"}; echo "${x%\"}"; }; done < /etc/os-release)
t "update-version $v"
t "update-cmdline $(cat /proc/cmdline)"
t "update-slots $($BBU slots 2>&1 | tr '\n' ' ')"
t "update-labels $(labels)"
n=0
while ! wget -qO- http://127.0.0.1:8080/good/SHA256SUMS > /dev/null 2>&1 && [ $n -lt 30 ]; do sleep 1; n=$((n + 1)); done

if [ "$v" = 1 ]; then
    c=$($BBU check 2>&1)
    t "update-check-output $c"
    if [ "$c" = 2 ]; then ok update-check; else bad update-check "check said '$c'"; fi

    # a package whose SHA256SUMS has the wrong hash: nothing may change but the slot is wiped
    before=$(labels)
    nz=$(dd if=/dev/vda2 bs=1M count=1 2> /dev/null | tr -d '\0' | wc -c)
    [ "$nz" -gt 0 ] || bad update-precond "slot is empty before the test"
    BB_UPDATE_URL=http://127.0.0.1:8080/bad $BBU install 2> /run/bad.err
    rc=$?
    sed -e 's/^/update-bad-stderr: /' /run/bad.err | while read -r l; do t "$l"; done
    t "update-bad-rc $rc"
    if [ "$rc" = 4 ]; then ok update-bad-rc; else bad update-bad-rc "rc $rc"; fi
    if [ "$(labels)" = "$before" ]; then ok update-bad-labels; else bad update-bad-labels "$(labels)"; fi
    nz=$(dd if=/dev/vda2 bs=1M count=1 2> /dev/null | tr -d '\0' | wc -c)
    if [ "$nz" = 0 ]; then ok update-bad-wiped; else bad update-bad-wiped "$nz non-zero bytes"; fi

    # an activate hook whose first command fails: sh -e must stop it (exit 7), nothing is
    # selected, no marker
    printf 'false\ntouch /run/hook-ran\n' > /run/failhook
    before=$(labels)
    BB_UPDATE_ACTIVATE=/run/failhook $BBU install 2> /run/hook.err
    rc=$?
    if [ "$rc" = 7 ] && [ ! -e /run/hook-ran ] && [ ! -e /run/bb-update.installed ] && [ "$(labels)" = "$before" ]; then
        ok update-hook-e
    else
        bad update-hook-e "rc $rc $(ls /run/hook-ran /run/bb-update.installed 2>&1 | tr '\n' ' ')"
    fi

    # a hook that swaps the labels and then fails: exit 7, the marker stays (the table changed),
    # and the next installs (with the marker, and without it) refuse with exit 3 without
    # writing the slot
    printf 'swap_labels "$OLD_DEV" "$SLOT_DEV"\nfalse\n' > /run/swapfail
    BB_UPDATE_ACTIVATE=/run/swapfail $BBU install 2> /run/swapfail.err
    rc=$?
    t "update-swapfail-labels $(labels)"
    if [ "$rc" = 7 ] && [ -e /run/bb-update.installed ] && [ "$(labels)" = "root-spare root" ]; then
        ok update-swapfail-hook
    else
        bad update-swapfail-hook "rc $rc labels $(labels)"
    fi
    sum=$(dd if=/dev/vda2 bs=1M count=1 2> /dev/null | sha256sum)
    $BBU install 2> /run/refuse1.err
    rc1=$?
    rm -f /run/bb-update.installed
    $BBU install 2> /run/refuse2.err
    rc2=$?
    sum2=$(dd if=/dev/vda2 bs=1M count=1 2> /dev/null | sha256sum)
    sed -e 's/^/update-refuse-stderr: /' /run/refuse2.err | while read -r l; do t "$l"; done
    if [ "$rc1" = 3 ] && [ "$rc2" = 3 ] && [ "$sum" = "$sum2" ] && grep -q pending /run/refuse2.err; then
        ok update-refuse-pending
    else
        bad update-refuse-pending "rc $rc1 $rc2, slot changed: $([ "$sum" = "$sum2" ] && echo no || echo yes)"
    fi
    # back to the start: the labels as they were, no marker
    $SFD --no-reread --no-tell-kernel --part-label /dev/vda 1 root > /dev/null 2>&1
    $SFD --no-reread --no-tell-kernel --part-label /dev/vda 2 root-spare > /dev/null 2>&1
    rm -f /run/bb-update.installed
    if [ "$(labels)" = "root root-spare" ]; then ok update-restore; else bad update-restore "$(labels)"; fi

    # version order: 9 -> 10 needs a version sort
    c=$(BB_UPDATE_URL=http://127.0.0.1:8080/ten $BBU check 2>&1)
    if [ "$c" = 10 ]; then ok update-version-sort; else bad update-version-sort "newest of 9 and 10 is '$c'"; fi

    # the real one: installs to vda2 and swaps the labels
    $BBU install 2> /run/good.err
    rc=$?
    sed -e 's/^/update-stderr: /' /run/good.err | while read -r l; do t "$l"; done
    if [ "$rc" = 0 ]; then ok update-install; else bad update-install "rc $rc"; fi
    t "update-labels-after $(labels)"
    if [ "$(labels)" = "root-spare root" ]; then ok update-swapped; else bad update-swapped "$(labels)"; fi

    # a second install in the same boot (update.auto does this every interval) must not touch
    # the slot that now boots, nor swap the labels back
    $BBU install 2> /run/again1.err
    rc=$?
    c=$($BBU check 2>&1)
    # and without the marker (as after a lost /run) the label check refuses
    sum=$(dd if=/dev/vda2 bs=1M count=1 2> /dev/null | sha256sum)
    rm -f /run/bb-update.installed
    $BBU install 2> /run/again2.err
    rc2=$?
    sum2=$(dd if=/dev/vda2 bs=1M count=1 2> /dev/null | sha256sum)
    echo 2 > /run/bb-update.installed
    if [ "$rc" = 3 ] && [ "$rc2" = 3 ] && [ -z "$c" ] && [ "$sum" = "$sum2" ] \
        && [ "$(labels)" = "root-spare root" ]; then
        ok update-twice
    else
        bad update-twice "rc $rc $rc2 check '$c' labels $(labels)"
    fi
else
    c=$($BBU check 2>&1)
    if [ -z "$c" ]; then ok update-uptodate; else bad update-uptodate "check said '$c'"; fi
    $BBU install 2> /run/again.err
    rc=$?
    if [ "$rc" = 0 ]; then ok update-again; else bad update-again "rc $rc"; fi
    set -- $(df -k / | tail -n 1)
    t "update-free-kib $4"
    if [ "$4" -ge 32768 ]; then ok update-free-space; else bad update-free-space "$4 KiB free"; fi
    case "$($BBU slots 2>&1)" in
        "current /dev/vda2
target /dev/vda1") ok update-slot-b ;;
        *) bad update-slot-b "$($BBU slots 2>&1 | tr '\n' ' ')" ;;
    esac
fi
