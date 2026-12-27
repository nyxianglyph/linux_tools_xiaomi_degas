# shellcheck shell=bash
# SPDX-License-Identifier: GPL-2.0-only
# Sourced by the services that run a program of the stock system. Builds its
# root from Android slot A in the private mount namespace of the caller. The
# Android partitions are made read-only at the block layer first and mounted
# ro; /dev and /data are tmpfs. Sets $work, $root and the command prefix
# stock_chroot. The caller may define stop_children, which runs on exit.
umask 077
work=$(mktemp -d)
root=$work/root
mkdir "$root"
mounts=()
cleanup() {
	local i
	if declare -F stop_children >/dev/null; then stop_children; fi
	for ((i = ${#mounts[@]} - 1; i >= 0; i--)); do umount "${mounts[i]}" || true; done
	find "$work" -maxdepth 1 -type f -delete
	rmdir "$root" "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Block device of a logical partition of super, mapped on first use. The
# modem services already map vendor_a.
part_dev() {
	local d sp
	for d in /sys/class/block/dm-*; do
		[[ -e $d && $(<"$d/dm/name") == "$1" ]] && { echo "/dev/${d##*/}"; return; }
	done
	sp=$(readlink -f /dev/disk/by-partlabel/super)
	echo "/dev/$(/usr/local/sbin/lpmap "$sp" "$(<"/sys/class/block/${sp##*/}/dev")" "$1" 0)"
}

mount_part() {
	local dev
	dev=$(part_dev "$1_a")
	blockdev --setro "$dev"
	[[ $(blockdev --getro "$dev") == 1 ]]
	mount -t erofs -o ro,nosuid,nodev "$dev" "$2"
	mounts+=("$2")
}

# Device nodes for the program: the basic ones and those given
stock_devices() {
	local node major minor
	for node in null zero random urandom "$@"; do
		read -r major minor < <(stat -c '%t %T' "/dev/$node")
		mknod -m 0600 "$root/dev/$node" c "$((16#$major))" "$((16#$minor))"
		chown 1000:1000 "$root/dev/$node"
	done
}

mount_part system "$root"
for p in vendor system_ext product odm; do
	mount_part "$p" "$root/$p"
done
mount -t tmpfs -o nosuid,nodev tmpfs "$root/apex"
mounts+=("$root/apex")

for name in com.android.runtime com.android.i18n com.android.conscrypt com.android.tzdata; do
	mkdir "$root/apex/$name"
	apex=$root/system/apex/$name.apex
	if [[ ! -f $apex ]]; then
		# compressed APEX: the real one is a member of it
		unzip -p "$root/system/apex/$name.capex" original_apex > "$work/$name.apex"
		apex=$work/$name.apex
	fi
	unzip -p "$apex" apex_payload.img > "$work/$name.img"
	fs=$(blkid -s TYPE -o value "$work/$name.img")
	opts=loop,ro,nosuid,nodev
	[[ $fs != ext4 ]] || opts+=,noload
	mount -t "$fs" -o "$opts" "$work/$name.img" "$root/apex/$name"
	mounts+=("$root/apex/$name")
done

mount -t tmpfs -o nosuid,size=32m tmpfs "$root/dev"
mounts+=("$root/dev")
mount -t tmpfs -o nosuid,nodev,size=64m tmpfs "$root/data"
mounts+=("$root/data")

libraries=/vendor/lib64/mt6897:/vendor/lib64/hw:/vendor/lib64:/odm/lib64:/system_ext/lib64:/product/lib64:/system/lib64:/apex/com.android.runtime/lib64/bionic:/apex/com.android.i18n/lib64:/apex/com.android.conscrypt/lib64
# shellcheck disable=SC2034 # used by the caller
stock_chroot=(env -i PATH=/usr/bin:/usr/sbin LD_LIBRARY_PATH="$libraries"
	chroot --userspec=1000:1000 --groups=1000 "$root" /system/bin/env)
