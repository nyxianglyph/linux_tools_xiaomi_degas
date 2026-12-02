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

extern void *dlvsym(void *, const char *, const char *);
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

EGLBoolean eglChooseConfig(void *dpy, const EGLint *attr, void **cfg,
			   EGLint size, EGLint *num)
{
	if (!real_choose) {
		dlsym_fn d = get_dlsym();
		real_choose = (choose_fn)(d ? d(RTLD_NEXT, "eglChooseConfig") : 0);
	}
	return shim_choose(dpy, attr, cfg, size, num);
}
