/*
 * csARM round 357: mobile touch input bridge.
 *
 * The engine consumes mouse input through SDL events. This file lives inside
 * the SDL build and exposes the internal mouse entry points under stable
 * public names, so libmain.so (JNI exports for TouchOverlay) can inject
 * RELATIVE mouse motion and button presses from the Android touch layer.
 * SDL 2.0.2's touch->mouse emulation only produces absolute-positioned
 * motion events, which a first-person camera cannot use.
 */
#include "SDL_config.h"
#include "events/SDL_mouse_c.h"

void
SDL2Mobile_SendMouseDelta(int dx, int dy)
{
    SDL_SendMouseMotion(NULL, 0, 1, dx, dy);
}

void
SDL2Mobile_SendMouseButton(int state, int button)
{
    SDL_SendMouseButton(NULL, 0, (Uint8) state, (Uint8) button);
}
