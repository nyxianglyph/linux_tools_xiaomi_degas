# Common settings of the degas scripts; sourced, not run.
#
# Everything that belongs to one host or one phone comes from the environment
# or from tools/local.env (not tracked):
#   DEGAS_SERIAL        fastboot/adb serial of the phone
#   DEGAS_CLANG         bin directory of the clang toolchain
#   DEGAS_DTC           dtc binary
#   DEGAS_ANDROID_TREE  Android tree with mkbootimg and avbtool
#   DEGAS_STOCK_BOOT    stock boot image whose AVB props are copied
DEGAS_TOOLS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DEGAS_ROOT=${DEGAS_ROOT:-$(dirname "$DEGAS_TOOLS")}
if [ -f "$DEGAS_TOOLS/local.env" ]; then
	. "$DEGAS_TOOLS/local.env"
fi
export DEGAS_TOOLS DEGAS_ROOT

need() {
	local v
	for v in "$@"; do
		[ -n "${!v:-}" ] || { echo "set $v (environment or tools/local.env)" >&2; exit 1; }
	done
}
