#!/usr/bin/env bash
# Install the modules of out/degas and the stock firmware into the running
# Debian over ssh, then rebuild the module dependency index.
# usage: degas-push-modules.sh [--firmware]
set -euo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
O=$R/out/degas
ST=$R/out/modstage
SSH="ssh -oStrictHostKeyChecking=no -oUserKnownHostsFile=/dev/null -oConnectTimeout=8 -oBatchMode=yes root@172.16.42.1"

rm -rf "$ST"
"$R/tools/kmake.sh" degas INSTALL_MOD_PATH="$ST" INSTALL_MOD_STRIP=1 modules_install >/dev/null
KV=$(ls "$ST/lib/modules")
[ "$($SSH uname -r)" = "$KV" ] || { echo "PUSH_KV_MISMATCH running=$($SSH uname -r) built=$KV"; exit 1; }
tar -C "$ST" -cf - lib/modules | $SSH 'rm -rf /lib/modules/'"$KV"' && tar -C / -xf - && depmod -a '"$KV"
echo "PUSH_MODULES $KV $(find "$ST" -name '*.ko' | wc -l)"
if [ "${1:-}" = --firmware ]; then
	tar -C "$R/ref/degas-vendor-fw/vendor/firmware" -cf - . | $SSH 'mkdir -p /lib/firmware && tar -C /lib/firmware -xf -'
	tar -C "$R/ref/degas-vendor-fw/odm/firmware" -cf - . | $SSH 'tar -C /lib/firmware -xf -'
	echo "PUSH_FIRMWARE $($SSH 'find /lib/firmware -type f | wc -l')"
fi
