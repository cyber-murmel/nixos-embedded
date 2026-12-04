#!/usr/bin/env bash
# Serve the update packages of a `nix-build` of all machines over HTTP with Range
# support: serve-updates [-p PORT] [DIR]. Run it with `nix-shell --run serve-updates`.
set -euo pipefail
shopt -s nullglob

usage() {
  echo "usage: serve-updates [-p PORT] [DIR]" >&2
  exit 1
}

port=4142 # hexadecimal for "AB"
while getopts p: opt; do
  case $opt in
    p) port=$OPTARG ;;
    *) usage ;;
  esac
done
shift $((OPTIND - 1))
[ $# -le 1 ] || usage
dir=${1:-result/updates}

if [ ! -d "$dir" ]; then
  echo "serve-updates: $dir does not exist, build it with: nix-build" >&2
  exit 1
fi
cd "$dir"

echo "Serving:" */
echo "Line for nixos/custom.nix, for all machines (the file has to start with { config, ... }:):"
echo "  abImage.updateUrl = \"http://$(uname -n).local:$port/\${config.system.image.id}/\";"

exec python3 -m RangeHTTPServer "$port"
