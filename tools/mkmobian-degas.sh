#!/usr/bin/env bash
# Mobian (forky, Phosh) rootfs for the linux_scratch partition of degas. The
# Mali-G615 (v11) needs Mesa 26.3 or newer. The initramfs builds the USB
# gadget (ACM + NCM, fixed MACs).
# usage: mkmobian-degas.sh [out.img]
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/env.sh"
need DEGAS_CLANG
R=$DEGAS_ROOT
ST=$R/out/mobian-stage
IMG=${1:-$R/out/mobian-degas.img}
KV=$(cat "$R/out/degas/include/config/kernel.release")
SIZE_MB=86711		# linux_scratch is 88793056 KiB; the image file is sparse
PUBKEY=$HOME/.ssh/id_ed25519.pub
MKEY=$R/out/mobian.gpg	# apt reads it as _apt, which may not enter the checkout
DKEY=/usr/share/keyrings/debian-archive-keyring.gpg

[ -d "$R/out/modstage/lib/modules/$KV" ] || { echo "run modules_install into out/modstage first"; exit 1; }

install -m 644 "$R/mobian/mobian.gpg" "$MKEY"
# an interrupted run leaves /proc, /sys and /dev mounted in the stage
if findmnt -rn -o TARGET | grep -q "^$ST/"; then
	echo "unmount what is left under $ST first"; exit 1
fi
sudo rm -rf --one-file-system "$ST"
# no mesa-vulkan-drivers: panvk refuses Mali v11 and lavapipe is not used
sudo mmdebstrap --mode=root --arch=arm64 --variant=minbase \
	--include="mobian-phosh,mobian-phosh-phone,gnome-control-center,phosh-mobile-settings,nautilus,firefox-esr,openssh-server,sudo,locales,dnsmasq-base,network-manager,systemd-sysv,ca-certificates,nano,htop,kmod,zstd,iproute2,curl,python3,python3-dbus,python3-gi,alsa-utils,alsa-ucm-conf,geoclue-2.0,unzip" \
	--dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-include=/usr/share/doc/*/copyright' \
	--dpkgopt='path-exclude=/usr/share/man/*' --dpkgopt='path-exclude=/usr/share/info/*' \
	--dpkgopt='path-exclude=/usr/share/locale/*' --dpkgopt='path-include=/usr/share/locale/locale.alias' \
	--dpkgopt='path-include=/usr/share/locale/tr/*' --dpkgopt='path-include=/usr/share/locale/en*' \
	--dpkgopt='path-exclude=/usr/lib/locale/locale-archive' \
	--setup-hook="mkdir -p \$1/usr/share/keyrings && cp $MKEY \$1/usr/share/keyrings/mobian.gpg" \
	--customize-hook='printf "Package: *\nPin: release a=unstable\nPin-Priority: 100\n" > "$1/etc/apt/preferences.d/degas"' \
	--customize-hook="sed -i '/repo.mobian.org/d' \"\$1\"/etc/apt/sources.list" \
	--customize-hook='chroot "$1" useradd -m -s /bin/bash -G sudo,video,render,input,audio,plugdev,netdev,dialout mobian' \
	--customize-hook='cp -r "$1/etc/skel/." "$1/home/mobian/"; chown -R 1000:1000 "$1/home/mobian"' \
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
	"deb [signed-by=$DKEY] http://deb.debian.org/debian sid main"

# kernel modules and firmware
sudo mkdir -p "$ST/lib/modules"
sudo cp -a "$R/out/modstage/lib/modules/$KV" "$ST/lib/modules/"
sudo depmod -b "$ST" "$KV"
sudo mkdir -p "$ST/lib/firmware/arm/mali/arch11.8"
sudo cp -a "$R/ref/degas-vendor-fw/vendor/firmware/." "$ST/lib/firmware/"
sudo cp -a "$R/ref/degas-vendor-fw/odm/firmware/." "$ST/lib/firmware/"
# the AW88261 driver asks for the stock amplifier profile under its own name
sudo cp "$ST/lib/firmware/aw882xx_acf.bin" "$ST/lib/firmware/aw88261_acf.bin"
zstd -qdc /lib/firmware/arm/mali/arch11.8/mali_csffw.bin.zst |
	sudo tee "$ST/lib/firmware/arm/mali/arch11.8/mali_csffw.bin" >/dev/null
sudo chown -R 0:0 "$ST/lib/modules" "$ST/lib/firmware"

# Phosh scale for the 1220x2712 panel. The keyboard and many applications are
# at least 360 wide, which rules out 3.5
sudo mkdir -p "$ST/etc/phosh"
[ -f "$ST/etc/phosh/phoc.ini" ] || sudo cp "$ST/usr/share/phosh/phoc.ini" "$ST/etc/phosh/phoc.ini"
printf '\n[output:DSI-1]\nscale = 3.25\n' | sudo tee -a "$ST/etc/phosh/phoc.ini" >/dev/null
sudo install -d -o 1000 -g 1000 "$ST/home/mobian/.config" "$ST/home/mobian/.config/gtk-3.0"
sudo install -o 1000 -g 1000 -m 644 "$R/tools/rootfs-phosh/gtk.css" "$ST/home/mobian/.config/gtk-3.0/"
# one clear pulse for a key press; the default is made for weaker effects and is
# only felt when the finger leaves the key
sudo install -m 644 "$R/tools/rootfs-phosh/feedbackd.json" "$ST/usr/share/feedbackd/themes/xiaomi,degas.json"
# no bubble over the pressed key, it lags behind fast typing
sudo install -m 644 "$R/tools/rootfs-phosh/90_degas.gschema.override" "$ST/usr/share/glib-2.0/schemas/"
sudo chroot "$ST" /usr/lib/aarch64-linux-gnu/glib-2.0/glib-compile-schemas /usr/share/glib-2.0/schemas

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

# No device here takes firmware from fwupd; it woke up every hour
for u in fwupd.service fwupd-refresh.timer; do
	sudo ln -sf /dev/null "$ST/etc/systemd/system/$u"
done

sudo install -D -m 644 "$R/tools/rootfs-power/degas-journal.conf" \
	"$ST/etc/systemd/journald.conf.d/zz-degas.conf"
sudo install -D -m 644 "$R/tools/rootfs-phosh/90-degas-touch.rules" \
	"$ST/etc/udev/rules.d/90-degas-touch.rules"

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
# chvt runs before the compositor: afterwards systemd can hang up the terminal
# for it, which ends the compositor right after its start
sudo tee "$ST/etc/systemd/system/phosh.service.d/degas.conf" >/dev/null <<'EOF'
[Service]
Environment=LD_PRELOAD=/usr/local/lib/libdegas-eglshim.so
Environment=GSK_RENDERER=gl
ExecStartPost=
ExecStartPre=+chvt 7
EOF

sudo install -D -m 644 "$R/tools/rootfs-power/degas-memory.conf" \
	"$ST/etc/systemd/system/user-1000.slice.d/degas-memory.conf"
# D-Bus starts the menu applications that are DBusActivatable, the other units
# start applications of their own: none of them inherits the speed of Phosh
for u in mobi.phosh.Shell mobi.phosh.OSK dbus flatpak-portal calls-daemon \
	sm.puri.Chatty-daemon gnome-clocks; do
	sudo install -D -m 644 "$R/tools/rootfs-power/degas-speed.conf" \
		"$ST/etc/systemd/user/$u.service.d/degas-speed.conf"
done

# Mobian's image builder enables the session; mmdebstrap does not
sudo mkdir -p "$ST/etc/systemd/system/graphical.target.wants"
sudo ln -sf /usr/lib/systemd/system/phosh.service \
	"$ST/etc/systemd/system/graphical.target.wants/phosh.service"
sudo ln -sf /usr/lib/systemd/system/graphical.target "$ST/etc/systemd/system/default.target"
sudo install -D -m 644 "$R/tools/rootfs-power/degas-cpu.service" "$ST/etc/systemd/system/degas-cpu.service"
sudo ln -sf /etc/systemd/system/degas-cpu.service \
	"$ST/etc/systemd/system/graphical.target.wants/degas-cpu.service"
sudo install -D -m 755 "$R/tools/rootfs-power/degas-gpufreq" "$ST/usr/local/sbin/degas-gpufreq"
sudo install -m 644 "$R/tools/rootfs-power/degas-gpufreq.service" "$ST/etc/systemd/system/degas-gpufreq.service"
sudo ln -sf /etc/systemd/system/degas-gpufreq.service \
	"$ST/etc/systemd/system/graphical.target.wants/degas-gpufreq.service"

# LK slows down every start until it hears that a boot completed
sudo install -D -m 755 "$R/tools/rootfs-boot/degas-boot-ok" "$ST/usr/local/sbin/degas-boot-ok"
sudo install -m 755 "$R/tools/rootfs-boot/degas-slot-ok" "$ST/usr/local/sbin/degas-slot-ok"
sudo install -D -m 644 "$R/tools/rootfs-boot/degas-boot-ok.service" "$ST/etc/systemd/system/degas-boot-ok.service"
sudo mkdir -p "$ST/etc/systemd/system/multi-user.target.wants"
sudo ln -sf /etc/systemd/system/degas-boot-ok.service \
	"$ST/etc/systemd/system/multi-user.target.wants/degas-boot-ok.service"

# Wi-Fi: modules load in order from a service (udev must not autoload them);
# the service copies the NVRAM blob out of nvdata on first boot
sudo install -D -m 755 "$R/tools/rootfs-wifi/degas-wifi-load" "$ST/usr/local/sbin/degas-wifi-load"
sudo install -D -m 644 "$R/tools/rootfs-wifi/degas-wifi.service" "$ST/etc/systemd/system/degas-wifi.service"
sudo install -D -m 644 "$R/tools/rootfs-wifi/degas-wifi.conf" "$ST/etc/modprobe.d/degas-wifi.conf"
sudo install -D -m 644 "$R/tools/rootfs-wifi/90-degas-wifi.conf" \
	"$ST/etc/NetworkManager/conf.d/90-degas-wifi.conf"
sudo mkdir -p "$ST/etc/systemd/system/multi-user.target.wants"
sudo ln -sf /etc/systemd/system/degas-wifi.service \
	"$ST/etc/systemd/system/multi-user.target.wants/degas-wifi.service"

# Bluetooth and GNSS share the CONNSYS core with Wi-Fi and load after it
sudo install -D -m 755 "$R/tools/rootfs-wifi/degas-radio-load" "$ST/usr/local/sbin/degas-radio-load"
sudo install -D -m 644 "$R/tools/rootfs-wifi/degas-radio.service" "$ST/etc/systemd/system/degas-radio.service"
sudo ln -sf /etc/systemd/system/degas-radio.service \
	"$ST/etc/systemd/system/multi-user.target.wants/degas-radio.service"

# CPU and SoC temperatures, guarded like Wi-Fi
sudo install -D -m 755 "$R/tools/rootfs-power/degas-lvts-load" "$ST/usr/local/sbin/degas-lvts-load"
sudo install -D -m 644 "$R/tools/rootfs-power/degas-lvts.service" "$ST/etc/systemd/system/degas-lvts.service"
sudo install -D -m 644 "$R/tools/rootfs-power/degas-lvts.conf" "$ST/etc/modprobe.d/degas-lvts.conf"
sudo install -m 644 "$R/tools/rootfs-power/degas-power.conf" "$ST/etc/modprobe.d/degas-power.conf"
sudo ln -sf /etc/systemd/system/degas-lvts.service \
	"$ST/etc/systemd/system/multi-user.target.wants/degas-lvts.service"

# Modem: read-only NV views, the CCCI owner (modem boot + NV file service)
# and the ModemManager fork with the MediaTek MIPC plugin (build-mm-mtk.sh),
# which replaces the distribution binary through a drop-in
M=$R/tools/rootfs-modem
# built on top of the stage; delete the tar to rebuild it
[ -e "$R/out/mm-mtk.tar" ] || "$R/tools/build-mm-mtk.sh"
sudo tar -C "$ST" -xf "$R/out/mm-mtk.tar"
sudo install -D -m 644 "$ST/opt/mm-mtk/lib/udev/rules.d/77-mm-mtk-soc.rules" \
	"$ST/etc/udev/rules.d/77-mm-mtk-soc.rules"
# maps the stock logical partitions of super for the modem and GNSS services
sudo install -D -m 755 "$R/tools/initramfs/lpmap" "$ST/usr/local/sbin/lpmap"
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

# GNSS: the stock mnld from slot A, started by GeoClue through a socket
G=$R/tools/rootfs-gnss
mkdir -p "$R/out/gnss"
bionic_so() {
	$CLANG --target=aarch64-linux-android35 -O2 -fPIC -ffreestanding -shared -nostdlib -fuse-ld=lld \
		-Wl,--allow-shlib-undefined,--hash-style=both,-z,max-page-size=16384 -o "$1" "$2"
}
bionic_so "$R/out/gnss/gnss-properties.so" "$G/gnss-properties.c"
sudo install -D -m 644 "$R/tools/rootfs-stock/stock-root.sh" "$ST/usr/local/libexec/degas-stock/stock-root.sh"
sudo install -D -m 755 "$G/degas-gnss" "$ST/usr/local/sbin/degas-gnss"
sudo install -D -m 644 "$G/nmea.py" "$ST/usr/local/libexec/degas-gnss/nmea.py"
sudo install -m 644 "$R/out/gnss/gnss-properties.so" "$ST/usr/local/libexec/degas-gnss/"
sudo install -m 644 "$G/degas-gnss.socket" "$G/degas-gnss@.service" "$ST/etc/systemd/system/"
sudo install -D -m 644 "$G/90-degas-gnss.conf" "$ST/etc/geoclue/conf.d/90-degas-gnss.conf"
sudo mkdir -p "$ST/etc/systemd/system/sockets.target.wants"
sudo ln -sf /etc/systemd/system/degas-gnss.socket \
	"$ST/etc/systemd/system/sockets.target.wants/degas-gnss.socket"

# Speaker and microphone profile of the sound card
sudo install -d -m 755 "$ST/usr/share/alsa/ucm2/conf.d/Xiaomi_14T"
sudo install -m 644 "$R"/tools/rootfs-audio/ucm/*.conf "$ST/usr/share/alsa/ucm2/conf.d/Xiaomi_14T/"

# Call audio: connects the modem speech path of the AFE while a call is up
sudo install -d -m 755 "$ST/usr/libexec/degas-call-audio"
sudo install -m 644 "$R"/tools/rootfs-audio/call-audio/*.py "$ST/usr/libexec/degas-call-audio/"
sudo install -m 644 "$R"/tools/rootfs-audio/call-audio/*.service "$ST/etc/systemd/system/"
bionic_so "$R/out/gnss/speech-params.so" "$R/tools/rootfs-audio/call-audio/speech-params.c"
sudo install -m 644 "$R/out/gnss/speech-params.so" "$ST/usr/local/libexec/degas-stock/"
sudo install -m 755 "$R/tools/rootfs-audio/call-audio/degas-speech-params" "$ST/usr/local/sbin/"
sudo ln -sf /etc/systemd/system/degas-call-audio.service \
	"$ST/etc/systemd/system/multi-user.target.wants/degas-call-audio.service"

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
