#!/usr/bin/env bash
# Wi-Fi bring-up loop: push the connectivity modules, reboot, load them in
# order (they are blacklisted for udev on the phone), keep the kernel log.
# usage: degas-wifi-test.sh [--no-push]   log: out/conn-dmesg.log
set -u
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_SERIAL DEGAS_CLANG
R=$DEGAS_ROOT
C=$DEGAS_CLANG
KV=$(cat "$R/out/degas/include/config/kernel.release")
S=(ssh -oStrictHostKeyChecking=no -oUserKnownHostsFile=/dev/null -oBatchMode=yes -oConnectTimeout=5 root@172.16.42.1)
LOG=$R/out/conn-dmesg.log

wait_ssh() {
	for i in $(seq 1 40); do
		timeout 2 bash -c 'exec 3<>/dev/tcp/172.16.42.1/22' 2>/dev/null && return 0
		sleep 3
	done
	return 1
}

if [ "${1:-}" != --no-push ]; then
	ST=$(mktemp -d)
	(cd "$R/out/degas" && for k in $(find drivers/misc/mediatek/connectivity -name '*.ko'); do
		mkdir -p "$ST/$(dirname "$k")"
		"$C/llvm-strip" --strip-debug -o "$ST/$k" "$k"
	done)
	tar -C "$ST" -cf - drivers 2>/dev/null |
		"${S[@]}" "tar -m -C /lib/modules/$KV/kernel -xf - && sync"
	rm -rf "$ST"
fi
# Slot B is never marked successful, so every plain reboot spends one of
# LK's retries and it falls back to slot A; set_active b resets them.
# Shutdown can take ~90 s (phoc hangs in SIGTERM), so wait up to 3 min.
timeout 3 fastboot devices | grep -q $DEGAS_SERIAL ||
	"${S[@]}" 'systemctl reboot --reboot-argument=bootloader' 2>/dev/null
for i in $(seq 1 90); do timeout 3 fastboot devices | grep -q $DEGAS_SERIAL && break; sleep 2; done
FB=(timeout 10 fastboot -s $DEGAS_SERIAL)
"${FB[@]}" getvar product 2>&1 | grep -q 'product: degas' || { echo "WT_NO_FASTBOOT"; exit 1; }
"${FB[@]}" set_active b >/dev/null 2>&1
"${FB[@]}" reboot >/dev/null 2>&1
sleep 15
wait_ssh || { echo "WT_NO_SSH"; exit 1; }
sleep 5
"${S[@]}" 'for m in connadp connfem conninfra wmt_chrdev_wifi wlan_drv_gen4m_6897; do
	modprobe $m || echo "WT_MODPROBE_FAIL $m"; done; sleep 20; dmesg' > "$LOG" 2>/dev/null
"${S[@]}" 'echo "WT_NET $(ls /sys/class/net | tr "\n" " ")"' 2>/dev/null
echo "WT_LOG $(wc -l < "$LOG") lines"
