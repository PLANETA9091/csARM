#include <stddef.h>
#include <stdint.h>

// GL readback is bottom-up RGBA. ANativeWindow stride is in pixels.
// Fit the full viewport and keep the window opaque, including any bars.
static void csarm_present(void *bits, int width, int height, int stride, int format,
                          const unsigned char *rgba, int rw, int rh)
{
    if (!bits || !rgba || width <= 0 || height <= 0 || stride < width ||
        rw <= 0 || rh <= 0 || (format != 1 && format != 2 && format != 4))
        return;

    int w = width, h = height;
    if ((int64_t)width * rh > (int64_t)height * rw)
        w = (int)((int64_t)height * rw / rh);
    else
        h = (int)((int64_t)width * rh / rw);
    if (!w || !h) return;
    const int left = (width - w) / 2, top = (height - h) / 2;
    const int bpp = format == 4 ? 2 : 4;
    for (int y = 0; y < height; ++y) {
        unsigned char *dst = (unsigned char *)bits + (size_t)y * stride * bpp;
        const unsigned char *row = NULL;
        if (y >= top && y < top + h) {
            int sy = (int)((2LL * (y - top) + 1) * rh / (2LL * h));
            row = rgba + (size_t)(rh - 1 - sy) * rw * 4;
        }
        for (int x = 0; x < width; ++x, dst += bpp) {
            unsigned r = 0, g = 0, b = 0;
            if (row && x >= left && x < left + w) {
                size_t sx = (size_t)((2LL * (x - left) + 1) * rw / (2LL * w));
                r = row[4*sx]; g = row[4*sx + 1]; b = row[4*sx + 2];
            }
            if (format == 4)
                *(uint16_t *)dst = (uint16_t)((r >> 3) << 11 | (g >> 2) << 5 | (b >> 3));
            else {
                dst[0] = r; dst[1] = g; dst[2] = b; dst[3] = 255;
            }
        }
    }
}
