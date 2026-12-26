// SPDX-License-Identifier: GPL-2.0-only
/*
 * Preloaded into the stock mnld: supplies the properties Android init would
 * publish and the one factory record mnld reads through libnvram. Built
 * without the NDK, so the few bionic prototypes and constants are here.
 */
#define GPS_RECORD		"/data/gps-factory"
#define GPS_PAYLOAD_SIZE	52	/* followed by a two-byte file trailer */

#define PROP_VALUE_MAX		92
#define R_OK			4
#define O_RDONLY		0
#define O_NOFOLLOW		0100000
#define O_CLOEXEC		02000000
#define SEEK_SET		0
#define SEEK_END		2
#define RTLD_NOW		2
#define RTLD_NEXT		((void *)-1L)
#define NULL			((void *)0)

int snprintf(char *buf, unsigned long size, const char *fmt, ...);
int strcmp(const char *a, const char *b);
int access(const char *path, int mode);
int open(const char *path, int flags, ...);
long lseek(int fd, long offset, int whence);
int close(int fd);
void *dlopen(const char *name, int flags);
void *dlsym(void *handle, const char *symbol);
int dlclose(void *handle);

static const struct {
	const char *name;
	const char *value;
} device_properties[] = {
	{ "persist.vendor.connsys.chipid", "0x6897" },
	{ "vendor.connsys.gps.adie.chipid", "0x6637" },
	{ "vendor.connsys.driver.ready", "yes" },
};

int property_get(const char *name, char *value, const char *default_value)
{
	int (*original)(const char *, char *, const char *);

	if (!strcmp(name, "vendor.service.nvram_init") && !access(GPS_RECORD, R_OK))
		return snprintf(value, PROP_VALUE_MAX, "Ready");

	for (unsigned long i = 0; i < sizeof(device_properties) / sizeof(device_properties[0]); i++)
		if (!strcmp(name, device_properties[i].name))
			return snprintf(value, PROP_VALUE_MAX, "%s", device_properties[i].value);

	original = dlsym(RTLD_NEXT, "property_get");
	if (original)
		return original(name, value, default_value);
	return snprintf(value, PROP_VALUE_MAX, "%s", default_value ? default_value : "");
}

/* ABI of libnvram */
struct nvram_file {
	int fd;
	int lid;
	int read_only;
};

static int gps_fd = -1;

struct nvram_file NVM_GetFileDesc(int lid, int *size, int *count, _Bool read_only)
{
	struct nvram_file result = { -1, lid, 1 };
	const int *gps_lid;
	void *custom;
	int fd, match;

	if (!read_only || !size || !count || gps_fd != -1)
		return result;

	custom = dlopen("libcustom_nvram.so", RTLD_NOW);
	if (!custom)
		return result;
	gps_lid = dlsym(custom, "iAP_CFG_CUSTOM_FILE_GPS_LID");
	match = gps_lid && *gps_lid == lid;
	dlclose(custom);
	if (!match)
		return result;

	fd = open(GPS_RECORD, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (fd < 0)
		return result;
	if (lseek(fd, 0, SEEK_END) != GPS_PAYLOAD_SIZE + 2 || lseek(fd, 0, SEEK_SET)) {
		close(fd);
		return result;
	}

	*size = GPS_PAYLOAD_SIZE;
	*count = 1;
	result.fd = gps_fd = fd;
	return result;
}

_Bool NVM_CloseFileDesc(struct nvram_file file)
{
	if (gps_fd < 0 || file.fd != gps_fd)
		return 0;
	gps_fd = -1;
	return !close(file.fd);
}
