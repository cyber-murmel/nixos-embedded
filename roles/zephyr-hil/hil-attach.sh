#!/usr/bin/env bash
# Client side of the zephyr-hil role, runs on your PC (needs ssh, usbip and sudo).
#
#   hil-attach.sh <host> list                list the devices the runner exports
#   hil-attach.sh <host> attach <busid>      attach one of them as a local USB device
#   hil-attach.sh <host> detach <port>       detach it again (port from `sudo usbip port`)
#   hil-attach.sh <host> close               close the tunnel by hand
#
# usbipd on the runner listens on localhost only, so the traffic goes through an
# ssh -L tunnel to port 3240. The tunnel runs in the background (control socket) and
# is closed when the last attached device is detached. Export a device on the runner first: `hil-usb bind <busid>`.
# On the PC the vhci-hcd module is needed: sudo modprobe vhci-hcd
set -euo pipefail

user=${HIL_USER:-nixos}
localport=${HIL_PORT:-3240}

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

case $cmd in
list)
	tunnel_open
	sudo usbip --tcp-port "$localport" list -r 127.0.0.1
	;;
attach)
	[ $# -eq 3 ] || usage
	tunnel_open
	sudo modprobe vhci-hcd
	sudo usbip --tcp-port "$localport" attach -r 127.0.0.1 -b "$3"
	;;
detach)
	[ $# -eq 3 ] || usage
	sudo usbip detach -p "$3"
	# keep the tunnel while other devices are still attached
	if ! sudo usbip port | grep -q '^Port'; then tunnel_close; fi
	;;
close)
	tunnel_close
	;;
*)
	usage
	;;
esac
