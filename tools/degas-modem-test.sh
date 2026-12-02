#!/usr/bin/env bash
# Modem bring-up loop: flash a boot image (or just reboot), set up the
# read-only NV mounts, load the CCIF/DPMAIF modules, start the CCCI owner and
# keep the kernel log.   usage: degas-modem-test.sh [boot.img]
# Logs: out/modem-dmesg.log (kernel), out/modem-owner.log (owner journal;
# may quote NV file names, keep it local).
set -u
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_SERIAL
R=$DEGAS_ROOT
S=(ssh -oStrictHostKeyChecking=no -oUserKnownHostsFile=/dev/null -oBatchMode=yes -oConnectTimeout=5 root@172.16.42.1)
WAIT=${WAIT:-30}

if [ -n "${1:-}" ]; then
	"$R/tools/degas-flash-linux.sh" "$1" | grep -E 'FL_(BOOTB|NO|BAD|DONE)'
else
	timeout 3 fastboot devices | grep -q $DEGAS_SERIAL ||
		"${S[@]}" 'systemctl reboot --reboot-argument=bootloader' 2>/dev/null
	for i in $(seq 1 90); do timeout 3 fastboot devices | grep -q $DEGAS_SERIAL && break; sleep 2; done
	FB=(timeout 10 fastboot -s $DEGAS_SERIAL)
	"${FB[@]}" getvar product 2>&1 | grep -q 'product: degas' || { echo "MT_NO_FASTBOOT"; exit 1; }
	"${FB[@]}" set_active b >/dev/null 2>&1
	"${FB[@]}" reboot >/dev/null 2>&1
	sleep 15
fi
for i in $(seq 1 40); do
	timeout 2 bash -c 'exec 3<>/dev/tcp/172.16.42.1/22' 2>/dev/null && break
	sleep 3
done
# wait for the Wi-Fi service: it pulls ccci_md_all in through conninfra
for i in $(seq 1 30); do
	"${S[@]}" 'systemctl is-active -q degas-wifi && [ -e /dev/ccci_monitor ]' 2>/dev/null && break
	sleep 2
done

tar -C "$R/tools/rootfs-modem" -cf - mtk-ccci mtk-ccci.env degas-modem-mounts degas-modem-props 2>/dev/null | "${S[@]}" '
set -e; cd /tmp; rm -rf mc; mkdir mc; tar -m -C mc -xf -
install -m 755 mc/degas-modem-mounts mc/degas-modem-props /usr/local/sbin/
install -d -m 755 /usr/libexec/mtk-ccci /etc/mtk-ccci
install -m 644 mc/mtk-ccci/*.py /usr/libexec/mtk-ccci/
install -d -m 700 /var/lib/mtk-ccci /var/lib/mtk-ccci/private /var/lib/mtk-ccci/overlay
K=$(cat /proc/sys/kernel/osrelease); N=$(sha256sum /sys/kernel/notes | cut -d" " -f1)
sed -e "s/@KERNEL@/$K/" -e "s/@NOTES@/$N/" mc/mtk-ccci.env > /etc/default/mtk-ccci
/usr/local/sbin/degas-modem-mounts
/usr/local/sbin/degas-modem-props
modprobe ccci_ccif && modprobe ccci_dpmaif
set -a; . /etc/default/mtk-ccci; set +a
python3 /usr/libexec/mtk-ccci/start_owner.py --check' 2>&1 | grep -v Warning | sed 's/^/MT_PRE /'

timeout $((WAIT + 20)) "${S[@]}" 'sync; dmesg -C; dmesg -w' > "$R/out/modem-dmesg.log" 2>/dev/null &
sleep 3
"${S[@]}" "systemd-run --unit=mtk-ccci-owner --collect --property=EnvironmentFile=/etc/default/mtk-ccci --property=UMask=0077 /usr/bin/python3 /usr/libexec/mtk-ccci/start_owner.py >/dev/null 2>&1; sleep $WAIT; echo MT_STATE \$(head -1 /sys/kernel/ccci/boot) owner=\$(systemctl is-active mtk-ccci-owner); journalctl -u mtk-ccci-owner --no-pager -o cat" 2>/dev/null > "$R/out/modem-owner.log"
grep MT_STATE "$R/out/modem-owner.log"
# private CCCI log (runtime data, smem layout, EX dumps); local only
"${S[@]}" "timeout 8 cat /proc/ccci_dump" > "$R/out/modem-ccci-dump.txt" 2>/dev/null </dev/null
wait
echo "MT_LOG kernel=$(wc -l < "$R/out/modem-dmesg.log") owner=$(wc -l < "$R/out/modem-owner.log")"
