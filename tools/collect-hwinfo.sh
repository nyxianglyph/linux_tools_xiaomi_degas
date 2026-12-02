#!/usr/bin/env bash
# Read-only hardware dump from a running degas (Android, root via su).
# Collects what a mainline port needs: live FDT (LK-injected reserved-memory,
# /chosen atags), cmdline, iomem, clocks, pinctrl, regulators, buses, power
# supplies, dynamic partition layout. Writes only to /data/local/tmp on the phone.
#
# Only procfs/sysfs reads that touch no hardware registers. debugfs dumps such
# as clk/clk_summary read clock-gate registers of powered-down blocks: on
# degas a read of audiosys (0x11050008) with its domain off is a DEVAPC
# decode error and the phone resets at once (seen 2026-12-02). Do not add
# debugfs reads here.
#
# usage: collect-hwinfo.sh <adb-serial> <out-dir>
set -euo pipefail

SER=${1:?adb serial}
OUT=${2:?output dir}
A=(adb -s "$SER")

dev=$("${A[@]}" shell getprop ro.product.device | tr -d '\r')
[ "$dev" = degas ] || { echo "not degas: '$dev'"; exit 1; }
"${A[@]}" shell su -c id | grep -q 'uid=0' || { echo "no root"; exit 1; }

mkdir -p "$OUT"
R=/data/local/tmp/hwdump

"${A[@]}" shell su -c "sh -s" <<'EOF'
set +e
R=/data/local/tmp/hwdump
rm -rf $R; mkdir -p $R

cp /sys/firmware/fdt $R/live.dtb
cat /proc/cmdline > $R/cmdline.txt
cat /proc/bootconfig > $R/bootconfig.txt 2>/dev/null
cat /proc/iomem > $R/iomem.txt
cat /proc/interrupts > $R/interrupts.txt
cat /proc/modules > $R/modules.txt
cat /proc/cpuinfo > $R/cpuinfo.txt
uname -a > $R/uname.txt
getprop > $R/props.txt
dmesg > $R/dmesg.txt 2>/dev/null


for b in i2c spi spmi platform; do
  for d in /sys/bus/$b/devices/*; do
    [ -e $d ] || continue
    echo "$(basename $d) name=$(cat $d/name 2>/dev/null) of=$(cat $d/of_node/compatible 2>/dev/null | tr '\0' ' ') drv=$(basename $(readlink $d/driver 2>/dev/null) 2>/dev/null)"
  done > $R/bus-$b.txt
done

# power_supply uevents query the charger/gauge over I2C and stalled >60 s once; not collected.
ls /sys/class/power_supply/ > $R/power_supply.txt
for t in /sys/class/thermal/thermal_zone*; do echo "$(basename $t) $(cat $t/type)"; done > $R/thermal.txt 2>/dev/null
ls -l /dev/block/by-name/ > $R/by-name.txt
for b in /sys/block/sd*; do echo "$(basename $b) $(cat $b/size) $(cat $b/device/model 2>/dev/null)"; done > $R/blocks.txt
command -v lpdump >/dev/null && lpdump > $R/lpdump.txt 2>&1
cat /proc/partitions > $R/partitions.txt
ls -l /sys/class/drm/ > $R/drm.txt 2>/dev/null
cat /sys/class/graphics/fb0/modes /sys/class/graphics/fb0/virtual_size > $R/fb0.txt 2>/dev/null
ls /sys/class/input/ > $R/input.txt; for i in /sys/class/input/input*; do echo "$(basename $i) $(cat $i/name)"; done >> $R/input.txt
cat /proc/device-tree/chosen/bootargs > $R/dt-bootargs.txt 2>/dev/null
ls /proc/device-tree/chosen/ > $R/dt-chosen-props.txt
chmod -R a+r $R
EOF

"${A[@]}" pull "$R" "$OUT/" >/dev/null
"${A[@]}" shell su -c "rm -rf $R"
ls -la "$OUT/hwdump"
