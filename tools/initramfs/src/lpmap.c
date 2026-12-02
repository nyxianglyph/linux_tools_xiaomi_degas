// SPDX-License-Identifier: GPL-2.0-only
/*
 * Map one logical partition of an Android "super" partition with dm-linear.
 * usage: lpmap <super blockdev> <super maj:min> <partition> [slot]
 * Prints the dm minor of the new device ("dm-N") on success. nolibc, static.
 *
 * Layout (system/core/fs_mgr/liblp): 4 KiB reserved, primary + backup
 * geometry (4 KiB each), then metadata slots of metadata_max_size bytes.
 */
#include <linux/dm-ioctl.h>

#define LP_GEOMETRY_OFFSET	4096
#define LP_METADATA_OFFSET	(4096 * 3)
#define LP_GEOMETRY_MAGIC	0x616c4467
#define LP_HEADER_MAGIC		0x414c5030
#define LP_TARGET_LINEAR	0

struct lp_geometry {
	unsigned int magic;
	unsigned int struct_size;
	unsigned char checksum[32];
	unsigned int metadata_max_size;
	unsigned int metadata_slot_count;
	unsigned int logical_block_size;
} __attribute__((packed));

struct lp_table_desc {
	unsigned int offset;
	unsigned int num_entries;
	unsigned int entry_size;
} __attribute__((packed));

struct lp_header {
	unsigned int magic;
	unsigned short major, minor;
	unsigned int header_size;
	unsigned char header_checksum[32];
	unsigned int tables_size;
	unsigned char tables_checksum[32];
	struct lp_table_desc partitions, extents, groups, block_devices;
} __attribute__((packed));

struct lp_partition {
	char name[36];
	unsigned int attributes;
	unsigned int first_extent_index;
	unsigned int num_extents;
	unsigned int group_index;
} __attribute__((packed));

struct lp_extent {
	unsigned long long num_sectors;
	unsigned int target_type;
	unsigned long long target_data;
	unsigned int target_source;
} __attribute__((packed));

static unsigned char tables[65536];
static unsigned char dmbuf[16384];

static int die(const char *msg)
{
	write(2, "lpmap: ", 7);
	write(2, msg, strlen(msg));
	write(2, "\n", 1);
	return 1;
}

static int pread_all(int fd, void *buf, unsigned long len, long long off)
{
	unsigned char *p = buf;

	if (lseek(fd, off, SEEK_SET) != off)
		return -1;
	while (len) {
		long n = read(fd, p, len);

		if (n <= 0)
			return -1;
		p += n;
		len -= n;
	}
	return 0;
}

static void put_u64(char *s, unsigned long long v)
{
	char t[24];
	int i = 0;

	do {
		t[i++] = '0' + v % 10;
		v /= 10;
	} while (v);
	while (i)
		*s++ = t[--i];
	*s = 0;
}

static void dm_init(struct dm_ioctl *io, const char *name, unsigned int size)
{
	memset(io, 0, size);
	io->version[0] = DM_VERSION_MAJOR;
	io->data_size = size;
	io->data_start = sizeof(*io);
	strncpy(io->name, name, sizeof(io->name) - 1);
}

int main(int argc, char **argv)
{
	struct lp_geometry geo;
	struct lp_header hdr;
	struct dm_ioctl *io = (struct dm_ioctl *)dmbuf;
	const char *dev, *majmin, *part;
	unsigned int slot = 0, i, pos;
	unsigned long long start = 0;
	struct lp_partition *pp = 0;
	int fd, ctl;
	char out[32];

	if (argc < 4)
		return die("usage: lpmap <blockdev> <maj:min> <partition> [slot]");
	dev = argv[1];
	majmin = argv[2];
	part = argv[3];
	if (argc > 4)
		slot = argv[4][0] - '0';

	fd = open(dev, O_RDONLY);
	if (fd < 0)
		return die("cannot open super");
	if (pread_all(fd, &geo, sizeof(geo), LP_GEOMETRY_OFFSET) ||
	    geo.magic != LP_GEOMETRY_MAGIC)
		return die("bad geometry");
	if (slot >= geo.metadata_slot_count)
		return die("bad slot");
	if (pread_all(fd, &hdr, sizeof(hdr),
		      LP_METADATA_OFFSET + (long long)slot * geo.metadata_max_size) ||
	    hdr.magic != LP_HEADER_MAGIC)
		return die("bad metadata header");
	if (hdr.tables_size > sizeof(tables) ||
	    pread_all(fd, tables, hdr.tables_size,
		      LP_METADATA_OFFSET + (long long)slot * geo.metadata_max_size +
		      hdr.header_size))
		return die("cannot read tables");
	close(fd);

	for (i = 0; i < hdr.partitions.num_entries; i++) {
		struct lp_partition *p = (void *)(tables + hdr.partitions.offset +
						  i * hdr.partitions.entry_size);

		if (!strncmp(p->name, part, sizeof(p->name))) {
			pp = p;
			break;
		}
	}
	if (!pp || !pp->num_extents)
		return die("partition not found");

	ctl = open("/dev/mapper/control", O_RDWR);
	if (ctl < 0)
		return die("no /dev/mapper/control");

	dm_init(io, part, sizeof(*io));
	if (ioctl(ctl, DM_DEV_CREATE, io))
		return die("DM_DEV_CREATE failed");

	dm_init(io, part, sizeof(dmbuf));
	pos = sizeof(*io);
	for (i = 0; i < pp->num_extents; i++) {
		struct lp_extent *e = (void *)(tables + hdr.extents.offset +
					       (pp->first_extent_index + i) *
					       hdr.extents.entry_size);
		struct dm_target_spec *ts = (void *)(dmbuf + pos);
		char *params = (char *)(ts + 1);
		unsigned int len;

		if (e->target_type != LP_TARGET_LINEAR || e->target_source != 0)
			return die("unsupported extent");
		if (pos + sizeof(*ts) + 64 > sizeof(dmbuf))
			return die("too many extents");
		ts->sector_start = start;
		ts->length = e->num_sectors;
		strcpy(ts->target_type, "linear");
		strcpy(params, majmin);
		len = strlen(params);
		params[len++] = ' ';
		put_u64(params + len, e->target_data);
		len = sizeof(*ts) + strlen(params) + 1;
		len = (len + 7) & ~7U;
		ts->next = len;
		pos += len;
		start += e->num_sectors;
	}
	io->target_count = pp->num_extents;
	if (ioctl(ctl, DM_TABLE_LOAD, io))
		return die("DM_TABLE_LOAD failed");

	dm_init(io, part, sizeof(*io));
	if (ioctl(ctl, DM_DEV_SUSPEND, io))
		return die("DM resume failed");

	strcpy(out, "dm-");
	put_u64(out + 3, io->dev & 0xff);
	i = strlen(out);
	out[i++] = '\n';
	write(1, out, i);
	return 0;
}
