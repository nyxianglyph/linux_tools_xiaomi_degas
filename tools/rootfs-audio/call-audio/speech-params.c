// SPDX-License-Identifier: GPL-2.0-only
/*
 * Preloaded into a stock binary: asks the stock parser for the speech
 * parameters of the output in SPEECH_OUTPUT (1 earpiece, 2 speaker) and
 * writes them to stdout. Built without the NDK, so the few bionic
 * prototypes are here.
 */
#define RTLD_NOW	2
#define BUFFER_SIZE	0xc000
#define BUILTIN_MIC	0x80000004
#define MD_VERSION	0x3000	/* reported by the modem, 3.0 */
#define VOLUME		3	/* the middle one of 0 to 6 */

void *dlopen(const char *name, int flags);
void *dlsym(void *handle, const char *symbol);
char *dlerror(void);
char *getenv(const char *name);
long strtol(const char *s, char **end, int base);
long write(int fd, const void *buf, unsigned long count);
int dprintf(int fd, const char *fmt, ...);
void _exit(int status) __attribute__((noreturn));

/* std::vector<audio_devices_t>, which the parser only reads */
struct device_list {
	const unsigned int *begin, *end, *capacity;
};

/* ABI of libspeechparser_vendor */
struct attribute {
	struct device_list input, output;
	int volume;
	int scenario;		/* 0: speech on */
	int tty;
	unsigned short features;
	unsigned char custom, ipc_path, extra_mode, memory;
};

struct parameters {
	unsigned int size, used;
	void *data;
};

static unsigned char data[BUFFER_SIZE];

__attribute__((constructor)) static void run(void)
{
	static unsigned int input = BUILTIN_MIC, output;
	struct attribute attribute = {
		.input = { &input, &input + 1, &input + 1 },
		.output = { &output, &output + 1, &output + 1 },
		.volume = VOLUME,
	};
	struct parameters result = { BUFFER_SIZE, 0, data };
	int (*get)(void *, struct attribute *, struct parameters *);
	const char *value;
	unsigned int *version;
	void *lib;
	int ret;

	/* runs before the constructor of libc; the environment is empty until then */
	lib = dlopen("libspeechparser_vendor.so", RTLD_NOW);
	value = getenv("SPEECH_OUTPUT");
	if (!lib || !value) {
		dprintf(2, "speech-params: %s\n", lib ? "no output given" : dlerror());
		_exit(1);
	}
	get = dlsym(lib, "getParamBuffer");
	version = dlsym(lib, "gMD_version");
	if (!get || !version) {
		dprintf(2, "speech-params: unknown parser library\n");
		_exit(1);
	}

	output = strtol(value, 0, 0);
	*version = MD_VERSION;
	ret = get(0, &attribute, &result);
	if (ret || !result.used || result.used > BUFFER_SIZE) {
		dprintf(2, "speech-params: parser returned %d, %u bytes\n", ret, result.used);
		_exit(1);
	}
	_exit(write(1, data, result.used) != (long)result.used);
}
