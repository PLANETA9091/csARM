#include "csarm_present.h"
#include <dlfcn.h>
#include <stdlib.h>

// SwiftShader renders offscreen. Copy the completed window framebuffer
// on every swap, even when individual pixels or the entire scene are black.
typedef struct {
    int width, height, stride, format;
    void *bits;
    unsigned int reserved[6];
} CSARM_ANWB;
static void *CSARM_lastWin;

static int csarm_swap(void *window)
{
    typedef void (*GetInt)(unsigned, int *);
    typedef void (*Bind)(unsigned, unsigned);
    typedef void (*Read)(int, int, int, int, unsigned, unsigned, void *);
    typedef int (*Lock)(void *, CSARM_ANWB *, void *);
    typedef int (*Post)(void *);
    static Lock lock;
    static Post post;
    static unsigned char *pixels;
    static size_t capacity;
    static unsigned swaps;
    if (!window) return 0;
    if (!lock) {
        void *lib = dlopen("libandroid.so", RTLD_NOW | RTLD_LOCAL);
        if (!lib) return 0;
        lock = (Lock)dlsym(lib, "ANativeWindow_lock");
        post = (Post)dlsym(lib, "ANativeWindow_unlockAndPost");
    }
    GetInt get = (GetInt)dlsym(RTLD_DEFAULT, "gl4es_glGetIntegerv");
    Bind bind = (Bind)dlsym(RTLD_DEFAULT, "gl4es_glBindFramebuffer");
    Read readPixels = (Read)dlsym(RTLD_DEFAULT, "gl4es_glReadPixels");
    if (!lock || !post || !get || !bind || !readPixels) return 0;

    int vp[4] = {0}, previous = 0;
    get(0x0BA2 /* GL_VIEWPORT */, vp);
    const int w = vp[2], h = vp[3];
    if (w <= 0 || h <= 0 || (size_t)w > SIZE_MAX / 4 / h) return 0;
    size_t bytes = (size_t)w * h * 4;
    if (bytes > capacity) {
        unsigned char *next = (unsigned char *)realloc(pixels, bytes);
        if (!next) return 0;
        pixels = next;
        capacity = bytes;
    }

    // Only change the read binding. The renderer can keep a separate
    // draw FBO bound across the swap.
    const unsigned readTarget = 0x8CA8; // GL_READ_FRAMEBUFFER
    get(0x8CAA /* GL_READ_FRAMEBUFFER_BINDING */, &previous);
    if (previous) bind(readTarget, 0);
    readPixels(vp[0], vp[1], w, h, 0x1908, 0x1401, pixels);
    if (previous) bind(readTarget, (unsigned)previous);

    CSARM_ANWB buf = {0};
    if (lock(window, &buf, NULL) != 0) return 0;
    if (++swaps % 100 == 1) {
        size_t mid = ((size_t)(h/2) * w + w/2) * 4;
        CSARM_EGLW_LOG("SwapProbe #%u vp=%dx%d win=%dx%d read=%d rgb=%02x%02x%02x",
                       swaps, w, h, buf.width, buf.height, previous,
                       pixels[mid], pixels[mid+1], pixels[mid+2]);
    }
    csarm_present(buf.bits, buf.width, buf.height, buf.stride, buf.format, pixels, w, h);
    return post(window) == 0;
}
