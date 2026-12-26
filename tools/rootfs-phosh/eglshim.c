/*
 * GTK < 4.20 calls eglChooseConfig without EGL_RENDERABLE_TYPE, which
 * defaults to EGL_OPENGL_ES_BIT; Mesa built without GLES1 then returns no
 * config and GTK falls back to software Vulkan. Add EGL_OPENGL_ES2_BIT when
 * the caller did not ask for an API. libepoxy looks EGL up with dlsym(),
 * so dlsym is wrapped as well.
 */
typedef int EGLint;
typedef unsigned int EGLBoolean;
typedef EGLBoolean (*choose_fn)(void *, const EGLint *, void **, EGLint, EGLint *);
typedef void *(*dlsym_fn)(void *, const char *);

extern void *dlopen(const char *, int);
extern void *dlvsym(void *, const char *, const char *);
#define RTLD_LAZY 1
#define RTLD_NEXT ((void *)-1L)
#define EGL_NONE 0x3038
#define EGL_RENDERABLE_TYPE 0x3040
#define EGL_OPENGL_ES2_BIT 0x0004

static choose_fn real_choose;
static dlsym_fn real_dlsym;

static int same(const char *a, const char *b)
{
	while (*a && *a == *b) { a++; b++; }
	return *a == *b;
}

static dlsym_fn get_dlsym(void)
{
	if (!real_dlsym)
		real_dlsym = (dlsym_fn)dlvsym(RTLD_NEXT, "dlsym", "GLIBC_2.34");
	if (!real_dlsym)
		real_dlsym = (dlsym_fn)dlvsym(RTLD_NEXT, "dlsym", "GLIBC_2.17");
	return real_dlsym;
}

static EGLBoolean shim_choose(void *dpy, const EGLint *attr, void **cfg,
			      EGLint size, EGLint *num)
{
	EGLint fixed[128];
	int i = 0, n = 0;

	if (!attr)
		return real_choose(dpy, attr, cfg, size, num);
	for (; attr[i] != EGL_NONE && i < 120; i += 2)
		if (attr[i] == EGL_RENDERABLE_TYPE)
			return real_choose(dpy, attr, cfg, size, num);
	for (n = 0; n < i; n++)
		fixed[n] = attr[n];
	fixed[n++] = EGL_RENDERABLE_TYPE;
	fixed[n++] = EGL_OPENGL_ES2_BIT;
	fixed[n] = EGL_NONE;
	return real_choose(dpy, fixed, cfg, size, num);
}

void *dlsym(void *handle, const char *name)
{
	dlsym_fn d = get_dlsym();
	void *p = d ? d(handle, name) : 0;

	if (p && same(name, "eglChooseConfig")) {
		real_choose = (choose_fn)p;
		return (void *)shim_choose;
	}
	return p;
}

/*
 * Phosh offers the display scales that leave no remainder in either
 * dimension of the mode. For 1220x2712 those are 1, 1.33 and 2, all too small
 * to use. Let it offer the quarter steps as well, phoc renders them fine.
 */
float fmodf(float x, float y)
{
	static float (*real_fmodf)(float, float);

	if ((x == 1220 || x == 2712) && y >= 1 && y <= 4 && y * 4 == (int)(y * 4))
		return 0;
	if (!real_fmodf)
		real_fmodf = (float (*)(float, float))get_dlsym()(RTLD_NEXT, "fmodf");
	return real_fmodf(x, y);
}

EGLBoolean eglChooseConfig(void *dpy, const EGLint *attr, void **cfg,
			   EGLint size, EGLint *num)
{
	if (!real_choose) {
		dlsym_fn d = get_dlsym();
		real_choose = (choose_fn)d(RTLD_NEXT, "eglChooseConfig");
		/* not in the global scope when a plugin brought libEGL, as in Qt 5 */
		if (!real_choose)
			real_choose = (choose_fn)d(dlopen("libEGL.so.1", RTLD_LAZY),
						   "eglChooseConfig");
	}
	return shim_choose(dpy, attr, cfg, size, num);
}
