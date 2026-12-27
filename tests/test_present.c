#include <assert.h>
#include <string.h>
#include "../patches/gl4es/csarm_present.h"

int main(void)
{
    // Bottom row blue/white, top row red/green. Ignore source alpha.
    const unsigned char src[] = {0,0,255,0, 255,255,255,0, 255,0,0,0, 0,255,0,0};
    unsigned char frame[2][5][4];
    memset(frame, 42, sizeof frame);
    csarm_present(frame, 4, 2, 5, 1, src, 2, 2);
    const unsigned char expected[][4] = {
        {0,0,0,255}, {255,0,0,255}, {0,255,0,255}, {0,0,0,255}, {42,42,42,42},
        {0,0,0,255}, {0,0,255,255}, {255,255,255,255}, {0,0,0,255}, {42,42,42,42}
    };
    assert(!memcmp(frame, expected, sizeof frame));
    uint16_t rgb[4][2];
    csarm_present(rgb, 2, 4, 2, 4, src, 2, 2);
    const uint16_t packed[] = {0,0, 0xf800,0x07e0, 0x001f,0xffff, 0,0};
    assert(!memcmp(rgb, packed, sizeof rgb));
    unsigned char scaled[4][4][4];
    csarm_present(scaled, 4, 4, 4, 2, src, 2, 2);
    for (int y = 0; y < 4; ++y)
        for (int x = 0; x < 4; ++x)
            assert(!memcmp(scaled[y][x], frame[y/2][1+x/2], 4));
    return 0;
}
