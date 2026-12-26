#!/usr/bin/env bash
# Write the staged Phosh rootfs to linux_scratch over ssh. LK fastboot does not
# list that partition, so the phone has to run Linux from another root (the old
# super/linux one). Everything on linux_scratch is replaced.
# usage: degas-install-root.sh [stage dir]
set -euo pipefail
. "$(dirname "$(readlink -f "$0")")/env.sh"
ST=${1:-$DEGAS_ROOT/out/mobian-stage}
S=(ssh -oStrictHostKeyChecking=no -oUserKnownHostsFile=/dev/null -oLogLevel=ERROR
	-oBatchMode=yes -oConnectTimeout=5 root@172.16.42.1)

[ -x "$ST/usr/lib/systemd/systemd" ] || { echo "no rootfs in $ST"; exit 1; }
if findmnt -rn -o TARGET | grep -q "^$ST/"; then
	echo "something is still mounted under $ST"; exit 1
fi

# userdata (Android) is the neighbour on the same disk: identify the target by
# name, check that it does not overlap userdata and that nothing uses it
"${S[@]}" 'sh -eu' <<'EOF'
p() { cat "/sys/class/block/$1/$2"; }
d=$(readlink -f /dev/disk/by-partlabel/linux_scratch); n=${d##*/}
u=$(readlink -f /dev/disk/by-partlabel/userdata); u=${u##*/}
grep -q '^PARTNAME=linux_scratch$' "/sys/class/block/$n/uevent"
grep -q '^PARTNAME=userdata$' "/sys/class/block/$u/uevent"
if [ $(($(p "$u" start) + $(p "$u" size))) -gt "$(p "$n" start)" ] &&
	[ $(($(p "$n" start) + $(p "$n" size))) -gt "$(p "$u" start)" ]; then
	echo "REFUSED: linux_scratch overlaps userdata"; exit 1
fi
[ -z "$(findmnt -rn -S "$d")" ] || { echo "REFUSED: $d is mounted"; exit 1; }
mkfs.ext4 -q -F -L mobian_root "$d"
mkdir -p /run/newroot
mount "$d" /run/newroot
EOF

sudo tar -C "$ST" --one-file-system --numeric-owner --acls --xattrs --xattrs-include='*' -cf - . |
	"${S[@]}" 'tar -C /run/newroot --numeric-owner --acls --xattrs --xattrs-include="*" --warning=no-timestamp -xpf -'
"${S[@]}" 'df -h /run/newroot | tail -1; umount /run/newroot && e2fsck -fn /dev/disk/by-partlabel/linux_scratch 2>&1 | tail -1'
echo "INSTALL_ROOT_OK"
