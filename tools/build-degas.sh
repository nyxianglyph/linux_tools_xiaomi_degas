#!/usr/bin/env bash
# Configure (if needed) and build the degas kernel with the S1 initramfs built in.
# The initramfs list is outside the kernel tree, so it is set in out/degas/.config
# only, never in the tracked degas.config.
# usage: build-degas.sh [--reconfig] [make targets...]   (default: Image.gz)
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_CLANG
ROOT=$DEGAS_ROOT
T=$DEGAS_TOOLS
O=$ROOT/out/degas
CLANG=$DEGAS_CLANG

if [ "${1:-}" = --reconfig ] || [ ! -f "$O/.config" ]; then
	[ "${1:-}" = --reconfig ] && shift
	"$T/kmake.sh" degas defconfig
	(cd "$ROOT/linux" && PATH=$CLANG:/usr/bin:/bin ARCH=arm64 \
		scripts/kconfig/merge_config.sh -m -O "$O" "$O/.config" arch/arm64/configs/degas.config)
fi
"$ROOT/linux/scripts/config" --file "$O/.config" \
	--set-str INITRAMFS_SOURCE "$T/initramfs/degas.list" \
	--set-val INITRAMFS_ROOT_UID 0 --set-val INITRAMFS_ROOT_GID 0
"$T/kmake.sh" degas olddefconfig
exec "$T/kmake.sh" degas -j"$(nproc)" "${@:-Image.gz}"
