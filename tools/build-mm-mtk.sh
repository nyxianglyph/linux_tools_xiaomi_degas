#!/usr/bin/env bash
# Build the modemmanager-mtk-soc fork (ModemManager 1.24.2 + the MediaTek
# CCCI/MIPC plugin) for the Mobian rootfs. The build runs in an arm64
# overlay on top of out/mobian-stage (qemu-user), so the stage itself is not
# touched. Result: out/mm-mtk.tar (prefix /opt/mm-mtk).
# usage: build-mm-mtk.sh
set -euo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
SRC=$R/ref/qqcandy/modemmanager-mtk-soc
B=$R/out/mmbuild
M=$B/root

# local fixes on top of the fork (applied once)
for p in "$R"/tools/patches/mm-mtk-soc-*.patch; do
	git -C "$SRC" apply --check -R "$p" 2>/dev/null || git -C "$SRC" apply "$p"
done

cleanup() {
	for d in dev/pts dev proc sys; do sudo umount -q "$M/$d" 2>/dev/null || true; done
	sudo umount -q "$M" 2>/dev/null || true
}
trap cleanup EXIT

sudo mkdir -p "$B/upper" "$B/work" "$M"
mountpoint -q "$M" || sudo mount -t overlay overlay \
	-o "lowerdir=$R/out/mobian-stage,upperdir=$B/upper,workdir=$B/work" "$M"
for d in proc sys dev dev/pts; do sudo mount --bind "/$d" "$M/$d"; done
sudo rm -f "$M/etc/resolv.conf"
sudo cp /etc/resolv.conf "$M/etc/resolv.conf"
# keep the meson build directory between runs; cp -a keeps mtimes, so ninja
# only rebuilds what changed (a full build under qemu-user takes a while)
sudo mkdir -p "$M/build/mm"
sudo rm -rf "$M/build/dest"
sudo cp -a "$SRC/." "$M/build/mm/"

sudo chroot "$M" /bin/bash -euo pipefail -c '
export DEBIAN_FRONTEND=noninteractive
# the image was installed with sid at the default priority, so the build
# overlay has to resolve -dev packages against sid as well
rm -f /etc/apt/preferences.d/degas
apt-get update -q >/dev/null
# the stage carries a newer libc6 (pulled in with Mesa from experimental)
V=$(dpkg-query -W -f="\${Version}" libc6)
apt-get install -y -q --no-install-recommends "libc6-dev=$V" "libc-dev-bin=$V" >/dev/null
apt-get install -y -q --no-install-recommends \
	meson ninja-build gcc libc6-dev pkg-config gettext python3 xsltproc \
	libglib2.0-dev libglib2.0-dev-bin libgudev-1.0-dev libsystemd-dev \
	libdbus-1-dev >/dev/null
cd /build/mm
[ -e build/build.ninja ] || meson setup build --prefix=/opt/mm-mtk --buildtype=release \
	--auto-features=disabled -Dplugin_generic=enabled \
	-Dplugin_mtk_soc=enabled -Dqmi=false -Dqrtr=false -Dmbim=false \
	-Dintrospection=false -Dvapi=false -Dman=false -Dgtk_doc=false \
	-Dbash_completion=false -Dpolkit=no -Dtests=false \
	-Dudevdir=/opt/mm-mtk/lib/udev \
	-Dsystemdsystemunitdir=/opt/mm-mtk/lib/systemd/system \
	-Ddbus_policy_dir=/opt/mm-mtk/share/dbus-1/system.d > /build/setup.log 2>&1 ||
	{ tail -30 /build/setup.log; exit 1; }
ninja -C build > /build/ninja.log 2>&1 || { grep -E "error|FAILED" /build/ninja.log | head -30; exit 1; }
DESTDIR=/build/dest ninja -C build install > /build/install.log 2>&1
'
sudo tar -C "$M/build/dest" -cf "$R/out/mm-mtk.tar" opt
sudo chown "$(id -u):$(id -g)" "$R/out/mm-mtk.tar"
echo "MM_BUILD_OK $(stat -c %s "$R/out/mm-mtk.tar") bytes"
tar -tf "$R/out/mm-mtk.tar" | grep -E "sbin/ModemManager$|mtk-soc" | head
