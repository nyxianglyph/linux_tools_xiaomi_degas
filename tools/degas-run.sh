#!/usr/bin/env bash
# Run shell commands on the degas mainline initramfs over the ACM console.
# usage: degas-run.sh [-t secs] 'cmd1' 'cmd2' ...   (output on stdout)
# Each command goes as its own line ending in CR; one long line gets mangled.
set -euo pipefail
T=10
[ "${1:-}" = -t ] && { T=$2; shift 2; }
DEV=${DEGAS_ACM:-/dev/ttyACM0}
[ -c "$DEV" ] || { echo "no $DEV" >&2; exit 2; }
tag="__END_$$__"
out=$(mktemp)
stty -F "$DEV" raw -echo 115200
exec 3<>"$DEV"
timeout "$T" sed -u "/^$tag/q" <&3 >"$out" &
rd=$!
sleep 0.3
printf '\r' >&3
sleep 0.3
for c in "$@"; do printf '%s\r' "$c" >&3; sleep 0.3; done
printf 'echo %s\r' "$tag" >&3
wait $rd || true
exec 3>&-
tr -d '\r' <"$out" | grep -v "^$tag"
rm -f "$out"
