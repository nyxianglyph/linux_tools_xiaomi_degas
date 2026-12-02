#!/usr/bin/env bash
# Write the distro rootfs into super/linux (fastbootd) and a kernel into
# boot_b, then boot slot B. fastbootd lives in the stock slot A recovery, so
# slot A is made active before "reboot fastboot". Every fastboot call is
# bounded: fastboot waits forever for a device that is not in fastboot mode.
# usage: degas-flash-linux.sh <boot.img> [rootfs.img]
set -u
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_SERIAL
S=$DEGAS_SERIAL
T=$DEGAS_TOOLS
BOOT=${1:?boot.img}
ROOT=${2:-}
fb() { timeout "${FBT:-20}" fastboot -s $S "$@"; }
say() { echo "FL_$*"; }

in_fastboot() { timeout 5 fastboot devices | grep -q $S; }
userspace() { fb getvar is-userspace 2>&1 | grep -o 'is-userspace: [a-z]*'; }
wait_fb() {
	for i in $(seq 1 ${1:-45}); do in_fastboot && return 0; sleep 2; done
	return 1
}

if ! in_fastboot; then
	timeout 15 ssh -oStrictHostKeyChecking=no -oUserKnownHostsFile=/dev/null -oConnectTimeout=5 \
		-oBatchMode=yes root@172.16.42.1 'systemctl reboot --reboot-argument=bootloader' >/dev/null 2>&1
	wait_fb 20 || true
	if ! in_fastboot && ping -c1 -W1 172.16.42.1 >/dev/null 2>&1; then
		{ sleep 1.5; printf 'sync; /degas/degas-reboot bootloader\r\n'; sleep 2; } |
			timeout 8 socat -t 2 - TCP:172.16.42.1:23 >/dev/null 2>&1
	fi
	wait_fb 10 || "$T/degas-run.sh" -t 3 'sync; /degas/degas-reboot bootloader' >/dev/null 2>&1
	wait_fb || { say NO_FASTBOOT; exit 1; }
fi
fb getvar product 2>&1 | grep -q 'product: degas' || { say BADDEV; exit 1; }

if [ -n "$ROOT" ]; then
	if ! userspace | grep -q yes; then
		fb set_active a >/dev/null 2>&1
		fb reboot fastboot >/dev/null 2>&1
		sleep 5
		for i in $(seq 1 45); do userspace | grep -q yes && break; sleep 2; done
	fi
	userspace | grep -q yes || { say NO_FASTBOOTD; exit 1; }
	say "FASTBOOTD $(fb getvar partition-size:linux 2>&1 | grep -o 'partition-size:linux: .*')"
	FBT=1200 fb flash linux "$ROOT" > "$ROOT.flash.log" 2>&1
	say "FLASH_LINUX $? $(grep -m1 -E 'FAILED' "$ROOT.flash.log")"
	fb reboot bootloader >/dev/null 2>&1
	sleep 5
	for i in $(seq 1 45); do userspace | grep -q no && break; sleep 2; done
fi

FBT=120 fb flash boot_b "$BOOT" >/dev/null 2>&1; say "BOOTB $?"
fb set_active b >/dev/null 2>&1
fb reboot >/dev/null 2>&1
for i in $(seq 1 75); do
	ping -c1 -W1 172.16.42.1 >/dev/null 2>&1 && { say "PING_UP $(date +%T)"; break; }
	sleep 2
done
for i in $(seq 1 45); do
	timeout 2 bash -c 'exec 3<>/dev/tcp/172.16.42.1/22' 2>/dev/null && { say "SSH_UP $(date +%T)"; break; }
	sleep 2
done
say DONE
