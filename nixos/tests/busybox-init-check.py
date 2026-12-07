#!/usr/bin/env python3
"""Host side check of the busybox-init QEMU test (nixos/tests/busybox-init.nix).

Reads the files the test derivation leaves in a result directory: serial.log (required),
qemu.status, fsck.log and closure.txt (when present). Rerunnable on an existing result:

    python3 nixos/tests/busybox-init-check.py [-v] result [--case s31|split-store|lowmem]

The directory may also come from BUSYBOX_INIT_DIR and the case from BUSYBOX_INIT_CASE
(default: the name suffix of the directory, else s31). Exit status 0 when all checks pass,
1 on a failed check (unittest), 2 on a usage error. Memory numbers ("MEAS" lines) are printed,
never asserted.
"""
import os
import re
import sys
import unittest

CASES = ("s31", "split-store", "lowmem", "lowmem-32", "update")


def parse_args(argv):
    args, rest, case, d = [], [], None, None
    it = iter(argv)
    for a in it:
        if a == "--case":
            case = next(it, None)
        elif a.startswith("-"):
            rest.append(a)
        else:
            d = a
    return d, case, rest


DIR, CASE, UNITTEST_ARGS = parse_args(sys.argv[1:])
DIR = DIR or os.environ.get("BUSYBOX_INIT_DIR")
if not DIR or not os.path.isdir(DIR):
    print("usage: busybox-init-check.py [-v] <result dir> [--case NAME]", file=sys.stderr)
    sys.exit(2)
if not CASE:
    CASE = os.environ.get("BUSYBOX_INIT_CASE")
if not CASE:
    m = re.search(r"busybox-init-test-(.+)$", os.path.realpath(DIR))
    CASE = m.group(1) if m else "s31"
if CASE not in CASES:
    print("unknown case %r, one of %s" % (CASE, ", ".join(CASES)), file=sys.stderr)
    sys.exit(2)


def read(name, required=False):
    path = os.path.join(DIR, name)
    if not os.path.exists(path):
        if required:
            print("missing %s" % path, file=sys.stderr)
            sys.exit(2)
        return None
    with open(path, errors="replace") as f:
        return f.read()


LOG = read("serial.log", required=True)
LINES = [l.rstrip("\r") for l in LOG.splitlines()]


def first(pattern):
    """Index of the first serial line matching the regex, or None."""
    rx = re.compile(pattern)
    for i, l in enumerate(LINES):
        if rx.search(l):
            return i
    return None


class Boot(unittest.TestCase):
    def test_no_panic(self):
        self.assertNotRegex(LOG, r"Kernel panic|BUG:|Oops:|emergency shell")

    def test_pid1_is_busybox(self):
        self.assertIsNotNone(first(r"^TEST pid1 ok$"), "pid1 marker missing or failed")
        self.assertIsNotNone(first(r"^TEST pid1-exe .*/bin/busybox$"))

    def test_init_started(self):
        self.assertIsNotNone(first(r"^\[init\] booting system configuration "))
        self.assertIsNotNone(first(r"^\[init\] starting init$"))

    def test_oneshot_order(self):
        a = first(r"^\[init\] order-a$")
        b = first(r"^\[init\] order-b$")
        s = first(r"^\[init\] selftest$")
        self.assertIsNotNone(a, "order-a did not run")
        self.assertIsNotNone(b, "order-b did not run")
        self.assertLess(a, b)
        self.assertIsNotNone(s)
        self.assertLess(b, s)
        self.assertIsNotNone(first(r"^TEST order ok$"), "file written in order a, b")

    def test_no_failed_oneshot(self):
        self.assertNotRegex(LOG, r"\[init\] \S+ (failed|skipped)")

    def test_respawn_restarts_crashing_service(self):
        self.assertIsNotNone(first(r"^TEST crash first start"))
        self.assertIsNotNone(first(r"^TEST crash-restart ok$"))

    def test_logread(self):
        self.assertIsNotNone(first(r"^TEST logread-logger ok$"))
        self.assertIsNotNone(first(r"^TEST logread-service ok$"))

    def test_device_modes_and_unprivileged_user(self):
        self.assertIsNotNone(first(r"^TEST devmodes ok$"))
        self.assertIsNotNone(first(r"^TEST userdev ok$"))

    def test_prestart_sees_path_and_environment(self):
        self.assertIsNotNone(first(r"^TEST prestart-env ok$"))
        self.assertIsNotNone(first(r"^TEST prestart-path ok$"))

    def test_etc(self):
        self.assertIsNotNone(first(r"^TEST passwd ok$"))

    def test_no_failed_markers(self):
        self.assertNotRegex(LOG, r"(?m)^TEST \S+ FAIL")

    def test_poweroff(self):
        self.assertIsNotNone(first(r"^TEST poweroff$"))
        self.assertIsNotNone(first(r"reboot: Power down"), "kernel did not power down")

    def test_qemu_status(self):
        st = read("qemu.status")
        if st is None:
            self.skipTest("no qemu.status")
        self.assertEqual(st.strip(), "0", "qemu exit status (124 = timeout)")

    def test_fsck_clean(self):
        fs = read("fsck.log")
        if fs is None:
            self.skipTest("no fsck.log")
        self.assertIn("e2fsck status 0", fs)
        self.assertRegex(fs, r"Filesystem state:\s+clean")
        self.assertNotIn("needs_recovery", fs, "journal not replayed: unclean unmount")

    def test_store_options(self):
        if CASE.startswith("lowmem"):
            self.skipTest("mount line not required")
        m = [l for l in LINES if re.search(r"^TEST mount \S+ /nix/store ", l)]
        self.assertTrue(m, "/nix/store not in /proc/mounts output")
        self.assertRegex(m[-1], r"nosuid")
        self.assertRegex(m[-1], r"nodev")
        if CASE == "split-store":
            self.assertRegex(m[-1], r"squashfs")
            self.assertRegex(m[-1], r"[ ,]ro[ ,]")
        else:
            self.assertRegex(m[-1], r"ext4")


@unittest.skipUnless(CASE in ("s31", "update"), "closure assertions are for the S31 shapes")
class Closure(unittest.TestCase):
    # the update case carries sfdisk, which needs the util-linux libraries (and nothing else)
    FORBIDDEN = re.compile(
        r"^/nix/store/[a-z0-9]{32}-(perl|bash|%ssystemd)" % ("" if CASE == "update" else "util-linux|")
    )
    STUB = re.compile(r"-busyboxinit-no-systemd$")

    def test_closure(self):
        text = read("closure.txt")
        self.assertIsNotNone(text, "closure.txt missing")
        paths = text.split()
        self.assertGreater(len(paths), 10)
        bad = [p for p in paths if self.FORBIDDEN.match(p) and not self.STUB.search(p)]
        self.assertEqual(bad, [], "forbidden packages in the closure")

    def test_sfdisk_only(self):
        if CASE != "update":
            self.skipTest("update case only")
        paths = read("closure.txt").split()
        # util-linux may only come as library output (sfdisk needs libfdisk and friends)
        extra = [p for p in paths if re.search(r"-util-linux", p) and not p.endswith("-lib")]
        self.assertEqual(extra, [], "more of util-linux than its libraries")
        self.assertTrue([p for p in paths if re.search(r"-sfdisk-only-[^/]*$", p)], "sfdisk-only missing")


@unittest.skipUnless(CASE == "update", "the update case only")
class Update(unittest.TestCase):
    """serial.log is the boot of version 1 (which runs the update), serial2.log the boot after it."""

    LOG2 = read("serial2.log") or ""

    def test_boot1_version_and_update(self):
        self.assertIsNotNone(first(r"^TEST update-version 1$"))
        self.assertIsNotNone(first(r"^TEST update-check-output 2$"), "check did not report 2")
        for m in (
            "check", "bad-rc", "bad-labels", "bad-wiped", "hook-e", "version-sort", "install",
            "swapped", "twice", "swapfail-hook", "refuse-pending", "restore",
        ):
            self.assertIsNotNone(first(r"^TEST update-%s ok$" % m), "update-%s" % m)
        self.assertIsNotNone(first(r"^TEST update-labels root root-spare$"))
        self.assertIsNotNone(first(r"^TEST update-labels-after root-spare root$"))

    def test_boot1_slots(self):
        self.assertIsNotNone(first(r"^TEST update-slots current /dev/vda1 target /dev/vda2 *$"))

    def test_boot2_runs_version_2_from_the_other_slot(self):
        self.assertRegex(self.LOG2, r"(?m)^TEST update-version 2\r?$")
        self.assertRegex(self.LOG2, r"(?m)^TEST update-slots current /dev/vda2 target /dev/vda1 *\r?$")
        self.assertRegex(self.LOG2, r"(?m)^TEST update-labels root-spare root\r?$")
        for m in ("uptodate", "again", "slot-b", "free-space"):
            self.assertRegex(self.LOG2, r"(?m)^TEST update-%s ok\r?$" % m)

    def test_boot2_clean(self):
        self.assertNotRegex(self.LOG2, r"Kernel panic|BUG:|Oops:|emergency shell")
        self.assertNotRegex(self.LOG2, r"(?m)^TEST \S+ FAIL")
        self.assertRegex(self.LOG2, r"reboot: Power down")


def report():
    """Measurements are printed, not asserted."""
    print("--- measurements (case %s) ---" % CASE)
    for l in LINES:
        if l.startswith("MEAS "):
            print(l)


if __name__ == "__main__":
    report()
    unittest.main(argv=[sys.argv[0]] + UNITTEST_ARGS)
