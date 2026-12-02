#!/usr/bin/env bash
# Kernel build wrapper: clean PATH, prebuilt clang, out-of-tree O= dir.
# usage: kmake.sh <outname> <make args...>
#   kmake.sh degas degas_defconfig
#   kmake.sh degas -j20 Image.gz dtbs modules
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_CLANG
ROOT=$DEGAS_ROOT
CLANG=$DEGAS_CLANG
OUT=$ROOT/out/${1:?outname}; shift
mkdir -p "$OUT"
export PATH=$CLANG:/usr/bin:/bin
exec make -C "$ROOT/linux" O="$OUT" ARCH=arm64 LLVM=1 "$@"
