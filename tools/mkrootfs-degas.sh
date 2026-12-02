#!/usr/bin/env bash
# Turn the mmdebstrap tarball into the ext4 image for the "linux" logical
# partition of super (0xE0000000 bytes). No chroot: services are enabled with
# plain symlinks and the root password hash is made on the host.
# usage: mkrootfs-degas.sh <base.tar> <out.img> [root password]
set -euo pipefail
TAR=${1:?base.tar}
IMG=${2:?out.img}
PW=${3:-degas}
SIZE=3758096384
ST=$(mktemp -d)
trap 'sudo rm -rf "$ST"' EXIT

sudo tar -C "$ST" -xpf "$TAR"

put() { sudo install -D -m "${2:-0644}" /dev/stdin "$ST$1"; }
link() { sudo mkdir -p "$(dirname "$ST$2")"; sudo ln -sf "$1" "$ST$2"; }

echo degas | put /etc/hostname
printf '127.0.0.1\tlocalhost\n127.0.1.1\tdegas\n::1\tlocalhost ip6-localhost\n' | put /etc/hosts
printf '# / is the dm-linear mapping of super/linux, mounted by the initramfs\n' | put /etc/fstab

put /etc/systemd/network/10-usb0.network <<'EOF'
[Match]
Name=usb0

[Network]
Address=172.16.42.1/24
DHCPServer=yes

[DHCPServer]
PoolOffset=1
PoolSize=8
EmitDNS=no
EmitRouter=no
EOF

put /etc/ssh/sshd_config.d/degas.conf <<'EOF'
ListenAddress 172.16.42.1
PermitRootLogin yes
EOF
# sshd can start before networkd has put the address on usb0.
echo 'net.ipv4.ip_nonlocal_bind = 1' | put /etc/sysctl.d/90-degas-ssh.conf

put /etc/systemd/logind.conf.d/degas.conf <<'EOF'
[Login]
HandlePowerKey=ignore
HandlePowerKeyLongPress=poweroff
EOF

U=/usr/lib/systemd/system
link $U/systemd-networkd.service /etc/systemd/system/multi-user.target.wants/systemd-networkd.service
link $U/systemd-networkd.socket /etc/systemd/system/sockets.target.wants/systemd-networkd.socket
link $U/serial-getty@.service /etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service
link $U/ssh.service /etc/systemd/system/multi-user.target.wants/ssh.service

H=$(openssl passwd -6 "$PW")
sudo sed -i "s|^root:[^:]*:|root:$H:|" "$ST/etc/shadow"
for k in "$HOME"/.ssh/id_ed25519.pub "$HOME"/.ssh/id_rsa.pub; do
	[ -f "$k" ] && sudo install -D -m 0600 "$k" "$ST/root/.ssh/authorized_keys" && break
done

sudo rm -f "$ST/etc/machine-id" && sudo touch "$ST/etc/machine-id"

rm -f "$IMG"
truncate -s $SIZE "$IMG"
sudo mkfs.ext4 -q -F -L degas-root -O ^metadata_csum_seed -d "$ST" "$IMG"
sudo chown "$(id -u):$(id -g)" "$IMG"
ls -la "$IMG"
sha256sum "$IMG"
