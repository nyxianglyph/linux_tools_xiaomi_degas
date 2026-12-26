#!/usr/bin/env bash
# Turn the pmbootstrap rootfs (Nura edge, Phosh, systemd, qemu-aarch64 target)
# into an ext4 image for the "linux" logical partition in degas' super:
# drop the qemu kernel, add our modules and firmware and the degas tweaks.
# usage: mknura-degas.sh [out.img]
set -euo pipefail
R=$(cd "$(dirname "$0")/.." && pwd)
SRC=$R/nura/work/chroot_rootfs_qemu-aarch64
ST=$R/out/nura-stage
IMG=${1:-$R/out/nura-degas.img}
KV=$(cat "$R/out/degas/include/config/kernel.release")
SIZE_MB=3584		# super/linux is 0xE0000000 bytes
PUBKEY=$HOME/.ssh/id_ed25519.pub

[ -x "$SRC/sbin/init" ] || [ -L "$SRC/sbin/init" ] || { echo "no rootfs at $SRC"; exit 1; }
[ -d "$R/out/modstage/lib/modules/$KV" ] || { echo "run modules_install into out/modstage first"; exit 1; }

sudo rm -rf "$ST"
sudo mkdir -p "$ST"
sudo rsync -aHAX --numeric-ids \
	--exclude='/var/cache/apk/*' --exclude='/boot/*' --exclude='/lib/modules/*' \
	--exclude='/proc/*' --exclude='/sys/*' --exclude='/dev/*' --exclude='/tmp/*' \
	--exclude='/run/*' "$SRC/" "$ST/"

# kernel modules and firmware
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
sudo cp "$ST/usr/share/phosh/phoc.ini" "$ST/etc/phosh/phoc.ini"
printf '\n[output:DSI-1]\nscale = 3.5\n' | sudo tee -a "$ST/etc/phosh/phoc.ini" >/dev/null

# usb0: the initramfs builds the NCM gadget; unudhcpd serves 172.16.42.2
sudo tee "$ST/etc/NetworkManager/system-connections/usb0.nmconnection" >/dev/null <<'EOF'
[connection]
id=usb0
type=ethernet
interface-name=usb0
autoconnect=true

[ethernet]

[ipv4]
method=manual
address1=172.16.42.1/24
never-default=true

[ipv6]
method=disabled
EOF
sudo chmod 600 "$ST/etc/NetworkManager/system-connections/usb0.nmconnection"

# ssh with the host key, for root and the default user
uid=$(awk -F: '$1=="user"{print $3":"$4}' "$ST/etc/passwd")
for h in root "home/user"; do
	sudo mkdir -p "$ST/$h/.ssh"
	sudo cp "$PUBKEY" "$ST/$h/.ssh/authorized_keys"
	sudo chmod 700 "$ST/$h/.ssh"
	sudo chmod 600 "$ST/$h/.ssh/authorized_keys"
done
sudo chown -R "$uid" "$ST/home/user/.ssh"

# Keep the initramfs gadget (fixed MACs, ACM console): usb-signaller would
# replace it with one that gets random MACs on every rebuild
for u in usb-signaller.service usb-signaller-developer-mode.service; do
	sudo ln -sf /dev/null "$ST/etc/systemd/system/$u"
done
sudo mkdir -p "$ST/etc/systemd/system/getty.target.wants"
sudo ln -sf /usr/lib/systemd/system/serial-getty@.service \
	"$ST/etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service"

# Resume does not bring USB back yet: no system sleep for now
for t in sleep suspend hibernate hybrid-sleep suspend-then-hibernate; do
	sudo ln -sf /dev/null "$ST/etc/systemd/system/$t.target"
done

# panvk refuses Mali v11, GTK must not fall back to lavapipe
sudo mkdir -p "$ST/etc/environment.d"
echo 'GSK_RENDERER=ngl' | sudo tee "$ST/etc/environment.d/90-degas.conf" >/dev/null

echo "staged: $(sudo du -sh "$ST" | cut -f1)"
rm -f "$IMG"
sudo mkfs.ext4 -q -F -L nura_root -d "$ST" "$IMG" "${SIZE_MB}M"
sudo chown "$(id -u):$(id -g)" "$IMG"
echo "image: $IMG $(stat -c %s "$IMG") bytes"
