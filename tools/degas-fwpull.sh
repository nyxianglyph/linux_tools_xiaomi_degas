#!/usr/bin/env bash
# Boot Android (slot A), copy the stock firmware trees to ref/degas-vendor-fw,
# then return to Linux on slot B. Read-only towards the phone.
set -u
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_SERIAL
S=$DEGAS_SERIAL
R=$DEGAS_ROOT
D=$R/ref/degas-vendor-fw
fb() { timeout "${FBT:-20}" fastboot -s $S "$@"; }
say() { echo "FW_$*"; }
in_fastboot() { timeout 5 fastboot devices | grep -q $S; }
wait_fb() { for i in $(seq 1 ${1:-45}); do in_fastboot && return 0; sleep 2; done; return 1; }

if ! in_fastboot; then
	timeout 15 ssh -oStrictHostKeyChecking=no -oUserKnownHostsFile=/dev/null -oConnectTimeout=5 \
		-oBatchMode=yes root@172.16.42.1 'systemctl reboot --reboot-argument=bootloader' >/dev/null 2>&1
	wait_fb 20 || { { sleep 1.5; printf 'sync; /degas/degas-reboot bootloader\r\n'; sleep 2; } |
		timeout 8 socat -t 2 - TCP:172.16.42.1:23 >/dev/null 2>&1; }
	wait_fb || { say NO_FASTBOOT; exit 1; }
fi
fb getvar product 2>&1 | grep -q 'product: degas' || { say BADDEV; exit 1; }
fb set_active a >/dev/null 2>&1
fb reboot >/dev/null 2>&1
b=0
for i in $(seq 1 100); do
	b=$(timeout 5 adb -s $S shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
	[ "$b" = 1 ] && break
	sleep 3
done
[ "$b" = 1 ] || { say NO_ANDROID; exit 1; }
say "ANDROID $(adb -s $S shell getprop ro.boot.slot_suffix | tr -d '\r')"

mkdir -p "$D"
for src in /vendor/firmware /odm/firmware /vendor/etc/firmware; do
	n=${src//\//_}
	timeout 300 adb -s $S shell "su -c 'tar -C / -cf - ${src#/} 2>/dev/null'" > "$D/$n.tar"
	say "TAR $src $(stat -c %s "$D/$n.tar")"
	tar -C "$D" -xf "$D/$n.tar" 2>/dev/null
done
find "$D" -type f ! -name '*.tar' | sed "s|$D/||" | sort > "$D/files.txt"
say "FILES $(wc -l < "$D/files.txt")"

timeout 15 adb -s $S reboot bootloader
wait_fb || { say NO_FASTBOOT_BACK; exit 1; }
fb set_active b >/dev/null 2>&1
fb reboot >/dev/null 2>&1
for i in $(seq 1 60); do
	timeout 2 bash -c 'exec 3<>/dev/tcp/172.16.42.1/22' 2>/dev/null && { say "LINUX_SSH $(date +%T)"; break; }
	sleep 2
done
say DONE
