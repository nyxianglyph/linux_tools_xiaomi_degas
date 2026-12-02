#!/usr/bin/env bash
# Mobian (forky, Phosh) rootfs for the "linux" logical partition in degas'
# super. Mesa comes from Debian experimental: forky's 26.2 does not know the
# Mali-G615 (v11). The initramfs builds the USB gadget (ACM + NCM, fixed MACs).
# usage: mkmobian-degas.sh [out.img]
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_CLANG
R=$DEGAS_ROOT
ST=$R/out/mobian-stage
IMG=${1:-$R/out/mobian-degas.img}
KV=7.3.6-degas+
SIZE_MB=3584		# super/linux is 0xE0000000 bytes
PUBKEY=$HOME/.ssh/id_ed25519.pub
MKEY=$R/mobian/mobian.gpg
DKEY=/usr/share/keyrings/debian-archive-keyring.gpg

[ -d "$R/out/modstage/lib/modules/$KV" ] || { echo "run modules_install into out/modstage first"; exit 1; }

# no mesa-vulkan-drivers: panvk refuses Mali v11 and lavapipe is not used
MESA="mesa-libgallium libegl-mesa0 libgbm1 libgl1-mesa-dri libglx-mesa0"

sudo rm -rf "$ST"
sudo mmdebstrap --mode=root --arch=arm64 --variant=minbase \
	--include="mobian-phosh,mobian-phosh-phone,gnome-control-center,phosh-mobile-settings,nautilus,firefox-esr,openssh-server,sudo,locales,dnsmasq-base,network-manager,systemd-sysv,ca-certificates,nano,htop,kmod,zstd,iproute2,curl,python3" \
	--dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-include=/usr/share/doc/*/copyright' \
	--dpkgopt='path-exclude=/usr/share/man/*' --dpkgopt='path-exclude=/usr/share/info/*' \
	--dpkgopt='path-exclude=/usr/share/locale/*' --dpkgopt='path-include=/usr/share/locale/locale.alias' \
	--dpkgopt='path-include=/usr/share/locale/tr/*' --dpkgopt='path-include=/usr/share/locale/en*' \
	--dpkgopt='path-exclude=/usr/lib/locale/locale-archive' \
	--setup-hook="mkdir -p \$1/usr/share/keyrings && cp $MKEY \$1/usr/share/keyrings/mobian.gpg" \
	--customize-hook='printf "Package: *\nPin: release a=experimental\nPin-Priority: 1\n\nPackage: *\nPin: release a=unstable\nPin-Priority: 100\n" > "$1/etc/apt/preferences.d/degas"' \
	--customize-hook="sed -i '/repo.mobian.org/d' \"\$1\"/etc/apt/sources.list" \
	--customize-hook="chroot \"\$1\" apt-get update" \
	--customize-hook="chroot \"\$1\" env DEBIAN_FRONTEND=noninteractive apt-get install -y \$(for p in $MESA; do echo \$p/experimental; done)" \
	--customize-hook='chroot "$1" useradd -m -s /bin/bash -G sudo,video,render,input,audio,plugdev,netdev,dialout mobian' \
	--customize-hook='echo mobian:1234 | chroot "$1" chpasswd' \
	--customize-hook='echo degas > "$1/etc/hostname"' \
	--customize-hook='chroot "$1" localedef -i en_US -f UTF-8 en_US.UTF-8' \
	--customize-hook='chroot "$1" localedef -i tr_TR -f UTF-8 tr_TR.UTF-8' \
	--customize-hook='ln -sf /usr/share/zoneinfo/Europe/Istanbul "$1/etc/localtime"; echo Europe/Istanbul > "$1/etc/timezone"' \
	--customize-hook='echo LANG=en_US.UTF-8 > "$1/etc/default/locale"' \
	--customize-hook='chroot "$1" apt-get clean' \
	forky "$ST" \
	"deb [signed-by=$DKEY] http://deb.debian.org/debian forky main contrib non-free non-free-firmware" \
	"deb [signed-by=$MKEY] http://repo.mobian.org forky main non-free-firmware" \
	"deb [signed-by=$DKEY] http://deb.debian.org/debian sid main" \
	"deb [signed-by=$DKEY] http://deb.debian.org/debian experimental main"

# kernel modules and firmware
sudo mkdir -p "$ST/lib/modules"
sudo cp -a "$R/out/modstage/lib/modules/$KV" "$ST/lib/modules/"
sudo depmod -b "$ST" "$KV"
sudo mkdir -p "$ST/lib/firmware/arm/mali/arch11.8"
sudo cp -a "$R/ref/degas-vendor-fw/vendor/firmware/." "$ST/lib/firmware/"
sudo cp -a "$R/ref/degas-vendor-fw/odm/firmware/." "$ST/lib/firmware/"
zstd -qdc /lib/firmware/arm/mali/arch11.8/mali_csffw.bin.zst |
	sudo tee "$ST/lib/firmware/arm/mali/arch11.8/mali_csffw.bin" >/dev/null
sudo chown -R 0:0 "$ST/lib/modules" "$ST/lib/firmware"

# Phosh scale for the 1220x2712 panel
sudo mkdir -p "$ST/etc/phosh"
[ -f "$ST/etc/phosh/phoc.ini" ] || sudo cp "$ST/usr/share/phosh/phoc.ini" "$ST/etc/phosh/phoc.ini"
printf '\n[output:DSI-1]\nscale = 3.5\n' | sudo tee -a "$ST/etc/phosh/phoc.ini" >/dev/null

# usb0 (NCM from the initramfs): 172.16.42.1, NetworkManager hands out leases
sudo tee "$ST/etc/NetworkManager/system-connections/usb0.nmconnection" >/dev/null <<'EOF'
[connection]
id=usb0
type=ethernet
interface-name=usb0
autoconnect=true

[ethernet]

[ipv4]
method=shared
address1=172.16.42.1/24
never-default=true

[ipv6]
method=disabled
EOF
sudo chmod 600 "$ST/etc/NetworkManager/system-connections/usb0.nmconnection"

# ssh with the host key for root and mobian; serial console on the ACM port
uid=$(awk -F: '$1=="mobian"{print $3":"$4}' "$ST/etc/passwd")
for h in root home/mobian; do
	sudo mkdir -p "$ST/$h/.ssh"
	sudo cp "$PUBKEY" "$ST/$h/.ssh/authorized_keys"
	sudo chmod 700 "$ST/$h/.ssh"
	sudo chmod 600 "$ST/$h/.ssh/authorized_keys"
done
sudo chown -R "$uid" "$ST/home/mobian/.ssh"
sudo mkdir -p "$ST/etc/systemd/system/getty.target.wants"
sudo ln -sf /usr/lib/systemd/system/serial-getty@.service \
	"$ST/etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service"

# Resume does not bring USB back yet: no system sleep for now
for t in sleep suspend hibernate hybrid-sleep suspend-then-hibernate; do
	sudo ln -sf /dev/null "$ST/etc/systemd/system/$t.target"
done

# GTK 4.24 still asks eglChooseConfig for no API (ES1 default) and gets no
# config from Mesa without GLES1, then draws with cairo: the shim adds ES2
CLANG=$DEGAS_CLANG/clang
mkdir -p "$R/out/eglshim"
$CLANG --target=aarch64-linux-gnu -O2 -fPIC -shared -nostdlib -fuse-ld=lld \
	-Wl,--allow-shlib-undefined -o "$R/out/eglshim/libdegas-eglshim.so" "$R/tools/rootfs-phosh/eglshim.c"
sudo install -D -m 755 "$R/out/eglshim/libdegas-eglshim.so" "$ST/usr/local/lib/libdegas-eglshim.so"
sudo mkdir -p "$ST/etc/environment.d" "$ST/etc/systemd/system/phosh.service.d"
printf 'GSK_RENDERER=gl\nLD_PRELOAD=/usr/local/lib/libdegas-eglshim.so\n' |
	sudo tee "$ST/etc/environment.d/90-degas.conf" >/dev/null
printf '[Service]\nEnvironment=LD_PRELOAD=/usr/local/lib/libdegas-eglshim.so\nEnvironment=GSK_RENDERER=gl\n' |
	sudo tee "$ST/etc/systemd/system/phosh.service.d/degas.conf" >/dev/null

# Mobian's image builder enables the session; mmdebstrap does not
sudo mkdir -p "$ST/etc/systemd/system/graphical.target.wants"
sudo ln -sf /usr/lib/systemd/system/phosh.service \
	"$ST/etc/systemd/system/graphical.target.wants/phosh.service"
sudo ln -sf /usr/lib/systemd/system/graphical.target "$ST/etc/systemd/system/default.target"

# Wi-Fi: modules load in order from a service (udev must not autoload them);
# the service copies the NVRAM blob out of nvdata on first boot
sudo install -D -m 755 "$R/tools/rootfs-wifi/degas-wifi-load" "$ST/usr/local/sbin/degas-wifi-load"
sudo install -D -m 644 "$R/tools/rootfs-wifi/degas-wifi.service" "$ST/etc/systemd/system/degas-wifi.service"
sudo install -D -m 644 "$R/tools/rootfs-wifi/degas-wifi.conf" "$ST/etc/modprobe.d/degas-wifi.conf"
sudo mkdir -p "$ST/etc/systemd/system/multi-user.target.wants"
sudo ln -sf /etc/systemd/system/degas-wifi.service \
	"$ST/etc/systemd/system/multi-user.target.wants/degas-wifi.service"

# Modem: read-only NV views, the CCCI owner (modem boot + NV file service)
# and the ModemManager fork with the MediaTek MIPC plugin (build-mm-mtk.sh),
# which replaces the distribution binary through a drop-in
M=$R/tools/rootfs-modem
[ -e "$R/out/mm-mtk.tar" ] || { echo "run tools/build-mm-mtk.sh first"; exit 1; }
sudo tar -C "$ST" -xf "$R/out/mm-mtk.tar"
sudo install -D -m 644 "$ST/opt/mm-mtk/lib/udev/rules.d/77-mm-mtk-soc.rules" \
	"$ST/etc/udev/rules.d/77-mm-mtk-soc.rules"
for f in degas-modem-mounts degas-modem-props degas-modem-prepare degas-modem-ready; do
	sudo install -D -m 755 "$M/$f" "$ST/usr/local/sbin/$f"
done
sudo install -d -m 755 "$ST/usr/libexec/mtk-ccci" "$ST/etc/mtk-ccci"
sudo install -m 644 "$M"/mtk-ccci/*.py "$ST/usr/libexec/mtk-ccci/"
sudo install -m 644 "$M/mtk-ccci.env" "$ST/etc/mtk-ccci/mtk-ccci.env.in"
sudo install -D -m 644 "$M/degas-modem.conf" "$ST/etc/modprobe.d/degas-modem.conf"
sudo install -D -m 644 "$M/ModemManager-degas.conf" \
	"$ST/etc/systemd/system/ModemManager.service.d/zz-degas.conf"
for u in degas-modem-prepare mtk-ccci-owner degas-modem-ready; do
	sudo install -m 644 "$M/$u.service" "$ST/etc/systemd/system/$u.service"
	sudo ln -sf "/etc/systemd/system/$u.service" \
		"$ST/etc/systemd/system/multi-user.target.wants/$u.service"
done

# gnome-session ignores SIGTERM at shutdown; do not wait the default 90 s
sudo mkdir -p "$ST/etc/systemd/system.conf.d" "$ST/etc/systemd/user.conf.d"
printf "[Manager]\nDefaultTimeoutStopSec=10s\n" |
	sudo tee "$ST/etc/systemd/system.conf.d/degas-stop.conf" \
		"$ST/etc/systemd/user.conf.d/degas-stop.conf" >/dev/null

# No RTC driver yet: systemd starts the clock at this file's mtime
sudo mkdir -p "$ST/var/lib/systemd/timesync"
sudo touch "$ST/var/lib/systemd/timesync/clock" "$ST/usr/lib/clock-epoch"

# The root is mounted by the initramfs; nothing else to mount
echo '# / is mounted by the degas initramfs' | sudo tee "$ST/etc/fstab" >/dev/null

echo "staged: $(sudo du -sh "$ST" | cut -f1)"
rm -f "$IMG"
sudo mkfs.ext4 -q -F -L mobian_root -d "$ST" "$IMG" "${SIZE_MB}M"
sudo chown "$(id -u):$(id -g)" "$IMG"
echo "image: $IMG $(stat -c %s "$IMG") bytes"
