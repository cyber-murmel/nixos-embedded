#!/usr/bin/env bash
# Client side of the zephyr-hil role, runs on your PC (needs ssh and usbip; sudo only
# if you are not set up for sudo-less use, see below).
#
#   hil-attach.sh <host> list                list the devices the runner exports
#   hil-attach.sh <host> attach <busid>      attach one of them as a local USB device
#   hil-attach.sh <host> detach <port>       detach it again (port from `usbip port`)
#   hil-attach.sh <host> close               close the tunnel by hand
#
# usbipd on the runner listens on localhost only, so the traffic goes through an
# ssh -L tunnel to port 3240. The tunnel runs in the background (control socket) and
# is closed when the last attached device is detached. Export a device on the runner first: `hil-usb bind <busid>`.
# On the PC the vhci-hcd module is needed. Attach and detach run without sudo when
# /sys/devices/platform/vhci_hcd.0/{attach,detach} are writable for you and /run/vhci_hcd
# is writable (group usbip, see README.md), else with sudo.
set -euo pipefail

user=${HIL_USER:-nixos}
localport=${HIL_PORT:-3240}
vhci=/sys/devices/platform/vhci_hcd.0
state=/run/vhci_hcd

usage() {
	echo "usage: ${0##*/} <host> list | attach <busid> | detach <port> | close" >&2
	exit 1
}

[ $# -ge 2 ] || usage
host=$1
cmd=$2
sock=${XDG_RUNTIME_DIR:-/tmp}/hil-attach-$host.sock

tunnel_up() {
	ssh -S "$sock" -O check "$user@$host" 2>/dev/null
}

tunnel_close() {
	if tunnel_up; then
		ssh -S "$sock" -O exit "$user@$host" 2>/dev/null || true
	fi
}

tunnel_open() {
	tunnel_up || ssh -f -N -M -o ExitOnForwardFailure=yes -S "$sock" -L "$localport:127.0.0.1:3240" "$user@$host"
}

# privileges <sysfs attribute>: sets $sudo to "sudo" (the attribute is not writable for
# you) or to nothing
privileges() {
	sudo=sudo
	if [ -w "$1" ]; then sudo=; fi
}

# state_dir_ok: the directory where usbip records its connections (created by the udev
# rule or tmpfiles of the group setup, usbip detach removes it when run as root)
state_dir_ok() {
	[ -d "$state" ] && [ -w "$state" ]
}

case $cmd in
list)
	tunnel_open
	usbip --tcp-port "$localport" list -r 127.0.0.1
	;;
attach)
	[ $# -eq 3 ] || usage
	tunnel_open
	privileges "$vhci/attach"
	if [ -z "$sudo" ] && ! state_dir_ok; then
		echo "$state is missing or not writable for you; re-plug or reload vhci-hcd (sudo modprobe -r vhci-hcd; sudo modprobe vhci-hcd) or run: sudo systemd-tmpfiles --create" >&2
		exit 1
	fi
	# shellcheck disable=SC2086
	if [ ! -e "$vhci" ]; then $sudo modprobe vhci-hcd; fi
	# shellcheck disable=SC2086
	$sudo usbip --tcp-port "$localport" attach -r 127.0.0.1 -b "$3"
	;;
detach)
	[ $# -eq 3 ] || usage
	privileges "$vhci/detach"
	# shellcheck disable=SC2086
	$sudo usbip detach -p "$3"
	# keep the tunnel while other devices are still attached
	ports=$(usbip port)
	if ! grep -q '^Port' <<<"$ports"; then tunnel_close; fi
	;;
close)
	tunnel_close
	;;
*)
	usage
	;;
esac
