// SPDX-License-Identifier: GPL-2.0-only
/* reboot with a restart command ("bootloader", "recovery", ...), nolibc static */
#include <linux/reboot.h>

int main(int argc, char **argv)
{
	syscall(__NR_sync);
	if (argc > 1)
		return syscall(__NR_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
			       LINUX_REBOOT_CMD_RESTART2, argv[1]);
	return syscall(__NR_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
		       LINUX_REBOOT_CMD_RESTART, 0);
}
