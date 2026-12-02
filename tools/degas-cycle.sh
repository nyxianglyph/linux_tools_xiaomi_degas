#!/usr/bin/env bash
# Linux (slot B) -> fastboot -> flash boot_b -> boot slot B again, without
# touching the keys. Falls back to an already-waiting fastboot device.
# usage: degas-cycle.sh <boot.img>
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_SERIAL
S=$DEGAS_SERIAL
IMG=${1:?boot.img}
T=$DEGAS_TOOLS
if ! fastboot devices | grep -q $S; then
	if [ -c /dev/ttyACM0 ]; then
		"$T/degas-run.sh" -t 3 'sync; /degas/degas-reboot bootloader' >/dev/null || true
	elif adb -s $S get-state >/dev/null 2>&1; then
		adb -s $S reboot bootloader
	else
		echo "device not reachable" >&2; exit 2
	fi
	for i in $(seq 1 45); do fastboot devices | grep -q $S && break; sleep 2; done
fi
fastboot -s $S getvar product 2>&1 | grep -q 'product: degas' || { echo "not degas" >&2; exit 3; }
fastboot -s $S flash boot_b "$IMG"
fastboot -s $S set_active b
fastboot -s $S reboot
for i in $(seq 1 60); do
	[ -c /dev/ttyACM0 ] && { sleep 1; echo "CYCLE_UP $(date +%T)"; exit 0; }
	sleep 2
done
echo "CYCLE_NO_USB"; exit 4
