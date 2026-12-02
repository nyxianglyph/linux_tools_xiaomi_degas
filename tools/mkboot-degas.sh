#!/usr/bin/env bash
# Pack the degas mainline kernel into a boot v4 image for slot B.
# The board DTB and the initramfs are inside Image.gz; LK keeps using the stock
# vendor_boot (DTB + dtbo) and its own cmdline, setup_arch() swaps in our DTB.
#
# usage: mkboot-degas.sh <out-boot.img> [props-from.img]
#   props-from.img: boot image whose AVB props (os_version, fingerprint,
#   security_patch) are copied; default is DEGAS_STOCK_BOOT.
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_DTC DEGAS_ANDROID_TREE
ROOT=$DEGAS_ROOT
E=$DEGAS_ANDROID_TREE
DTC=$DEGAS_DTC
OUTIMG=${1:?out boot.img}
PROPS=${2:-${DEGAS_STOCK_BOOT:?props image}}
K=$ROOT/out/degas/arch/arm64/boot/Image.gz
DTB=$ROOT/out/degas/arch/arm64/kernel/degas-board.dtb
BOOT_SIZE=67108864

[ -f "$K" ] || { echo "missing $K"; exit 1; }
[ -f "$DTB" ] || { echo "missing $DTB"; exit 1; }

# Refuse a DTB without the real reserved-memory map.
if "$DTC" -q -I dtb -O dts "$DTB" | grep -q "degas,reserved-memory-placeholder"; then
	echo "REFUSED: embedded DTB still has the reserved-memory placeholder."
	echo "Run tools/collect-hwinfo.sh and tools/fdt2reserved.py first."
	exit 2
fi
nfixed=$("$DTC" -q -I dtb -O dts "$DTB" | awk '/reserved-memory \{/{r=1} r&&/^\t\t[^ ]+ \{/{n++} r&&/^\t\};/{print n; exit}')
[ "${nfixed:-0}" -ge 5 ] || { echo "REFUSED: only ${nfixed:-0} reserved-memory nodes"; exit 2; }

python3 "$E/system/tools/mkbootimg/mkbootimg.py" \
	--header_version 4 --kernel "$K" --output "$OUTIMG"

args=()
while IFS= read -r line; do
	k=${line%% -> *}; v=${line#* -> \'}; v=${v%\'}
	args+=(--prop "$k:$v")
done < <(python3 -I "$E/external/avb/avbtool.py" info_image --image "$PROPS" |
	 sed -n "s/^ *Prop: \(com\.android\.build\.boot\.[a-z_]*\) -> /\1 -> /p")

python3 -I "$E/external/avb/avbtool.py" add_hash_footer --image "$OUTIMG" \
	--partition_name boot --partition_size $BOOT_SIZE "${args[@]}"
ls -la "$OUTIMG"
sha256sum "$OUTIMG"
