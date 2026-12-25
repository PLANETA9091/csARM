#!/bin/bash
# csARM — build gl4es (pinned bc4314d) for Android from one script.
# The patch sequence is the same one the CI gl4es job runs; it lives here so a
# developer can rebuild + debug the GL stack locally without a CI round trip.
#   usage: NDKROOT=/path/to/ndk build/setup_gl4es.sh [workspace_root] [abis]
#   out:   thirdparty/gl4es-<abi>/{libGL.so,libEGLgl4es.so}
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
R="$(cd "${1:-$SCRIPT_DIR/..}" && pwd)"
ABIS="${2:-x86_64 arm64-v8a}"
# NDKROOT is optional here (resolved per-ABI below, env > ANDROID_NDK_LATEST_HOME
# > $ANDROID_HOME/ndk/* > downloaded r27d); only prepend it when it is set.
if [ -n "${NDKROOT:-}" ] && [ -d "${NDKROOT:-/nonexistent}" ]; then
  export PATH="$NDKROOT/toolchains/llvm/prebuilt/linux-x86_64/bin:$PATH"
fi
mkdir -p "$R/.cache"

for ABI in $ABIS; do
  [ -f "$R/thirdparty/gl4es-$ABI/libGL.so" ] && [ "${FORCE:-0}" != "1" ] && {
    echo "gl4es-$ABI already built (FORCE=1 to rebuild)"; continue; }
  (
    set -euo pipefail
    cd "$R/.cache"
B="$R/thirdparty/gl4es-${ABI}"
if [ -n "${NDKROOT:-}" ] && [ -d "${NDKROOT:-/nonexistent}" ]; then
  echo "using NDKROOT from env: $NDKROOT"
elif [ -n "${ANDROID_NDK_LATEST_HOME:-}" ] && [ -d "${ANDROID_NDK_LATEST_HOME:-/nonexistent}" ]; then
  NDKROOT="$ANDROID_NDK_LATEST_HOME"
elif R27=$(ls -d "${ANDROID_HOME:-/nonexistent}"/ndk/* 2>/dev/null | sort -V | tail -1) && [ -n "$R27" ]; then
  NDKROOT="$R27"
else
  [ -f "$R/.cache/ndk.zip" ] || curl -sL -o "$R/.cache/ndk.zip" https://dl.google.com/android/repository/android-ndk-r27d-linux.zip
  unzip -q "$R/.cache/ndk.zip" -d "$R/.cache"
  NDKROOT="$R/.cache/android-ndk-r27d"
fi
echo "using NDK $NDKROOT ($(grep Pkg.Revision "$NDKROOT/source.properties" 2>/dev/null || echo unknown))"
rm -rf gl4es && git init -q gl4es && cd gl4es
git remote add origin https://github.com/ptitSeb/gl4es.git
git fetch -q --depth 1 origin bc4314d8369f169d3fa81c5ed1b46b3dba4e74a5
git checkout -q FETCH_HEAD
git config user.email csarm@local
git config user.name csarm
git rev-parse HEAD | tee ../gl4es_commit.txt

    for p in "$R"/patches/gl4es/*.patch; do
      [ -f "$p" ] || continue
      echo "applying $(basename "$p")"
      git apply --whitespace=nowarn "$p" || { echo "PATCH FAILED: $p"; exit 1; }
    done
# csARM round 65 fixup2: the NDK toolchain sets CMAKE_SYSTEM_NAME=Android,
# so src/CMakeLists.txt never takes the Linux GLX branch and libGL.so
# ships without glx/lookup.c - the EGL wrapper's gl4es_eglGetProcAddress
# then has no gl4es_glXGetProcAddress to link against (runs #208/#209
# ld.lld undefined-symbol failure).  Provide it as a local stub inside
# the wrapper TU: on Android the only correct answer for any glX name
# is NULL anyway.
sed -i 's|^void\* gl4es_eglGetProcAddress|void *gl4es_glXGetProcAddress(const char *name) { return NULL; }\nvoid* gl4es_eglGetProcAddress|' src/egl/lookup.c
grep -q "void \*gl4es_glXGetProcAddress" src/egl/lookup.c || { echo "::error::egl lookup stub patch failed"; exit 1; }
# csARM round 66: gl4es's constructor runs at dlopen (initialize_gl4es ->
# gl_init -> NewGLState(DEFAULT_STATE)) and glstate.c makes two contextless
# GLES queries (GL_VIEWPORT/GL_SCISSOR_BOX, GL_IMPLEMENTATION_COLOR_READ_*)
# unless built for AMIGAOS4/EMSCRIPTEN, whose guards read "if it's
# default_glstate, then there is probably no glcontext".  SwiftShader's
# es2::getContextLocked has no contextless tolerance and SEGVs (run #210:
# fault 0x140 in NewGLState -> glGetIntegerv).  Extend the same guards to
# ANDROID: the default state skips the queries (sane defaults pre-set),
# and per-context NewGLState(shared!=NULL) still queries with a live
# context.
# round 67: delimiter is @, NOT | - the pattern itself contains ||
# (sed -e #1 char 28 "unknown option to s" in run #211, both gl4es
# jobs died before building anything, no libEGLgl4es.so artifact,
# the map probe then pinned plain SwiftShader libEGL and togl got
# "OpenGL 0.0.0" / missing glGetError -> Sys_Error -> _exit(0)).
sed -i 's@#if defined(AMIGAOS4) || defined(__EMSCRIPTEN__)@#if defined(AMIGAOS4) || defined(__EMSCRIPTEN__) || defined(ANDROID)@' src/gl/glstate.c
[ "$(grep -c "defined(ANDROID)" src/gl/glstate.c)" -ge 6 ] || { echo "::error::glstate.c contextless-query guard patch failed"; exit 1; }
# csARM round 75: instrument the gl4es EGL passthrough + backend
# loader (tag CSARM_EGLW).  egl.c is a pure pass-through to the
# pinned SwiftShader backend and loader.c's open_lib decides WHICH
# .so actually backs gl4es - neither says anything under their own
# LOGD/nobanner gating, so the SDL -> libEGLgl4es.so -> gl4es ->
# SwiftShader chain was never attributed at runtime.  Log every
# load decision (override vs search, exact path) and every
# eglInitialize / eglCreateContext / eglCreateWindowSurface /
# eglMakeCurrent result UNCONDITIONALLY to logcat.  Cache key
# bumped egl4->egl5 so the instrumented libs actually rebuild.
sed -i 's@#include "../glx/hardext.h"@#include "../glx/hardext.h"\n\n#if defined(ANDROID) || defined(__ANDROID__)\n#include <android/log.h>\n/* csARM round 75: EGL-chain instrumentation (see ci.yml) */\n#define CSARM_EGLW_LOG(...) __android_log_print(ANDROID_LOG_INFO, "CSARM_EGLW", __VA_ARGS__)\n#else\n#define CSARM_EGLW_LOG(...) do {} while (0)\n#endif@' src/egl/egl.c
grep -q "CSARM_EGLW_LOG" src/egl/egl.c || { echo "::error::egl.c log macro patch failed"; exit 1; }
sed -i 's@    return egl_eglMakeCurrent(dpy, draw, read, ctx);@    EGLBoolean _csarm_rc = egl_eglMakeCurrent(dpy, draw, read, ctx);\n    CSARM_EGLW_LOG("eglMakeCurrent dpy=%p draw=%p read=%p ctx=%p -> %d", dpy, draw, read, ctx, (int)_csarm_rc);\n    return _csarm_rc;@' src/egl/egl.c
grep -q "eglMakeCurrent dpy=" src/egl/egl.c || { echo "::error::egl.c MakeCurrent patch failed"; exit 1; }
sed -i 's@    return egl_eglInitialize(dpy, major, minor);@    EGLBoolean _csarm_rc = egl_eglInitialize(dpy, major, minor);\n    CSARM_EGLW_LOG("eglInitialize dpy=%p -> %d ver=%d.%d", dpy, (int)_csarm_rc, major ? (int)*major : -1, minor ? (int)*minor : -1);\n    return _csarm_rc;@' src/egl/egl.c
grep -q "eglInitialize dpy=" src/egl/egl.c || { echo "::error::egl.c Initialize patch failed"; exit 1; }
sed -i 's@    return egl_eglCreateContext(dpy, config, share_context, (hardext.esversion == 1) ? egl_context_attrib : egl_context_attrib_es2);@    EGLContext _csarm_ctx = egl_eglCreateContext(dpy, config, share_context, (hardext.esversion == 1) ? egl_context_attrib : egl_context_attrib_es2);\n    CSARM_EGLW_LOG("eglCreateContext dpy=%p cfg=%p share=%p esver=%d -> %p", dpy, config, share_context, hardext.esversion, _csarm_ctx);\n    return _csarm_ctx;@' src/egl/egl.c
grep -q "eglCreateContext dpy=" src/egl/egl.c || { echo "::error::egl.c CreateContext patch failed"; exit 1; }
sed -i 's@    return egl_eglCreateWindowSurface(dpy, config, win, attrib_list);@    EGLSurface _csarm_surf = egl_eglCreateWindowSurface(dpy, config, win, attrib_list);\n    CSARM_EGLW_LOG("eglCreateWindowSurface dpy=%p cfg=%p win=%p -> %p", dpy, config, win, _csarm_surf);\n    return _csarm_surf;@' src/egl/egl.c
grep -q "eglCreateWindowSurface dpy=" src/egl/egl.c || { echo "::error::egl.c CreateWindowSurface patch failed"; exit 1; }
# csARM round 100: probe + MANUAL PRESENT inside the wrapper's swap.
# #256 verdict: EGL_CreateSurface=1 (single SDL surface, no second-surface
# theory), but SwapProbe=0 in every logcat although ANY path through the
# wrapper must hit gl4es_eglSwapBuffers => the ENGINE never swaps through
# SDL NOR through the wrapper: its own EGL (CSDLMgr::CreateHiddenGameWindow
# -> CEGL) dlopen()s "libEGL.so" by name and bionic resolves it to the
# SYSTEM goldfish EGL (the #202-era maps showed /system/lib64/libEGL.so).
# Its swap dies on "Surface::lock failed, already locked" (130x per map
# load, from the very first frame: render #1) - the stale holder from the
# SDL surface creation through the same window.  Two-part fix:
#   (a) the wrapper ships with SONAME "libEGL.so" (SUFFIX ".so" below) and
#       csarm_main preloads it RTLD_GLOBAL - every later dlopen of
#       "libEGL.so" (the engine's CEGL) returns the wrapper, so the
#       engine's create/MakeCurrent/swap ALL land here;
#   (b) gl4es_eglSwapBuffers presents the frame MANUALLY: lock the window
#       (libandroid via dlsym), glReadPixels the bound framebuffer, blit
#       it flipped into the locked buffer, unlockAndPost - the system
#       eglSwapBuffers is never called, so its broken lock state cannot
#       eat the frame.  Gate: blit once the probe sees non-black content;
#       until then (or if the window lock still fails) fall back to the
#       real passthrough swap, which is exactly today's behavior.
# The probe every 200 swaps gives the verdict either way:
#   rgb != 0 => content present => BLIT mode shows it on screen;
#   rgb == 0 after 2000 swaps => the render never drew.
# Verified locally on a pristine gl4es bc4314d clone (gcc -fsyntax-only).
sed -i 's@^EGLSurface gl4es_eglCreateWindowSurface(EGLDisplay dpy, EGLConfig config, EGLNativeWindowType win, const EGLint \*attrib_list) [{]@#include <dlfcn.h>\n#include <string.h>\n#include <stdlib.h>\n/* csARM round 100: manual present state (see the swap patch below) */\ntypedef struct { int width; int height; int stride; int format; void *bits; unsigned int reserved[6]; } CSARM_ANWB;\nstatic void *CSARM_lastWin = NULL;\nstatic int CSARM_gate = -1;\nstatic int CSARM_swapCount = 0;\nstatic int CSARM_lastFBO = 0;\nEGLSurface gl4es_eglCreateWindowSurface(EGLDisplay dpy, EGLConfig config, EGLNativeWindowType win, const EGLint *attrib_list) {@' src/egl/egl.c
grep -q "csARM round 100: manual present state" src/egl/egl.c || { echo "::error::egl.c r100 scope patch failed"; exit 1; }
sed -i 's@    return _csarm_surf;@    CSARM_lastWin = (void*)win;\n    return _csarm_surf;@' src/egl/egl.c
grep -q "CSARM_lastWin = (void\*)win;" src/egl/egl.c || { echo "::error::egl.c r100 win-cache patch failed"; exit 1; }
sed -i 's@    return egl_eglSwapBuffers(dpy, surface);@    /* csARM round 105: probe + manual present.  The r100 probe was\n     * vp-gated and stayed silent whenever the default-framebuffer\n     * viewport was empty at swap time, so SwapProbe=0 was ambiguous.\n     * This one logs every 100th swap UNCONDITIONALLY and opens the\n     * blit gate from fixed-point readbacks alone. */\n    CSARM_swapCount++;\n    if ( ( CSARM_swapCount % 100 ) == 1 )\n    {\n        void ( *pGetIV )( unsigned int, int * ) = ( void ( * )( unsigned int, int * ) )dlsym( RTLD_DEFAULT, "gl4es_glGetIntegerv" );\n        void ( *pReadPx )( int, int, int, int, unsigned int, unsigned int, void * ) = ( void ( * )( int, int, int, int, unsigned int, unsigned int, void * ) )dlsym( RTLD_DEFAULT, "glReadPixels" );\n        unsigned int ( *pGetErr )( void ) = ( unsigned int ( * )( void ) )dlsym( RTLD_DEFAULT, "glGetError" );\n        unsigned char px[2][64];\n        int vp[4];\n        int err = 0x9999;\n        vp[0] = vp[1] = vp[2] = vp[3] = 0;\n        memset( px, 0, sizeof( px ) );\n        void ( *pBindFB )( unsigned int, unsigned int ) = ( void ( * )( unsigned int, unsigned int ) )dlsym( RTLD_DEFAULT, "gl4es_glBindFramebuffer" );\n        int csarmFBO = 0;\n        if ( pGetIV ) pGetIV( 0x8CA1 /*GL_FRAMEBUFFER_BINDING*/, \&csarmFBO );\n        if ( csarmFBO == 0 \&\& pBindFB ) { pBindFB( 0x8D40 /*GL_FRAMEBUFFER*/, 0 ); if ( pGetErr ) (void)pGetErr(); }\n        if ( pGetIV ) pGetIV( 0x0BA2 /*GL_VIEWPORT*/, vp );\n        void ( *pG4RP )( int, int, int, int, unsigned int, unsigned int, void * ) = ( void ( * )( int, int, int, int, unsigned int, unsigned int, void * ) )dlsym( RTLD_DEFAULT, "gl4es_glReadPixels" );\n        if ( pG4RP )\n        {\n            pG4RP( 64, 64, 4, 4, 0x1908 /*GL_RGBA*/, 0x1401 /*GL_UNSIGNED_BYTE*/, px[0] );\n            if ( pGetErr ) err = (int)pGetErr();\n            pG4RP( 480, 270, 4, 4, 0x1908, 0x1401, px[1] );\n        }\n        else if ( pReadPx )\n        {\n            pReadPx( 64, 64, 4, 4, 0x1908, 0x1401, px[0] );\n            if ( pGetErr ) err = (int)pGetErr();\n            pReadPx( 480, 270, 4, 4, 0x1908, 0x1401, px[1] );\n        }\n        /* csARM round 317: FB0 empty while display alive -> the engine\n         * rendered into its own FBO and unbound it before swap.  Scan\n         * FBO ids 1..48 for content; remember the first HIT for blit. */\n        if ( CSARM_swapCount == 1 || ( CSARM_swapCount - 1 ) % 300 == 0 )\n        {\n            int ( *pCheckFB )( unsigned int ) = ( int ( * )( unsigned int ) )dlsym( RTLD_DEFAULT, "gl4es_glCheckFramebufferStatus" );\n            CSARM_EGLW_LOG( "FBO scan #%d start chk=%d", CSARM_swapCount, pCheckFB ? 1 : 0 );\n            if ( pBindFB \&\& pG4RP \&\& pCheckFB )\n            {\n                int id;\n                int nComp = 0;\n                for ( id = 1; id <= 255; id++ )\n                {\n                    unsigned char q[32];\n                    memset( q, 0, sizeof( q ) );\n                    pBindFB( 0x8D40, (unsigned int)id );\n                    if ( pGetErr ) (void)pGetErr();\n                    if ( pCheckFB( 0x8D40 ) == 0x8CD5 /*GL_FRAMEBUFFER_COMPLETE*/ )\n                    {\n                        nComp++;\n                        pG4RP( 64, 64, 2, 2, 0x1908, 0x1401, q );\n                        pG4RP( 480, 270, 2, 2, 0x1908, 0x1401, q + 4 );\n                        if ( q[0] | q[1] | q[2] | q[4] | q[5] | q[6] )\n                        {\n                            if ( CSARM_lastFBO == 0 ) CSARM_lastFBO = id;\n                            CSARM_EGLW_LOG( "FBO scan #%d id=%d COMPLETE HIT A=%02x%02x%02x B=%02x%02x%02x", CSARM_swapCount, id, q[0], q[1], q[2], q[4], q[5], q[6] );\n                        }\n                        else if ( CSARM_swapCount == 301 )\n                        {\n                            CSARM_EGLW_LOG( "FBO inv #%d id=%d complete BLACK A=%02x%02x%02x B=%02x%02x%02x", CSARM_swapCount, id, q[0], q[1], q[2], q[4], q[5], q[6] );\n                        }\n                    }\n                }\n                CSARM_EGLW_LOG( "FBO scan #%d done complete=%d lastFBO=%d", CSARM_swapCount, nComp, CSARM_lastFBO );\n                pBindFB( 0x8D40, (unsigned int)csarmFBO );\n                if ( pGetErr ) (void)pGetErr();\n            }\n        }\n        CSARM_EGLW_LOG( "SwapProbe #%d dlsym=%d/%d g4=%d vp=%dx%d fb=%d err=0x%x A=%02x%02x%02x B=%02x%02x%02x", CSARM_swapCount, pGetIV ? 1 : 0, pReadPx ? 1 : 0, pG4RP ? 1 : 0, vp[2], vp[3], csarmFBO, err, px[0][0], px[0][1], px[0][2], px[1][0], px[1][1], px[1][2] );\n        if ( CSARM_gate < 0 \&\& ( ( px[0][0] | px[0][1] | px[0][2] | px[1][0] | px[1][1] | px[1][2] ) || CSARM_lastFBO != 0 ) )\n        {\n            CSARM_gate = 1;\n            CSARM_EGLW_LOG( "present: BLIT mode ON (fixed-point readback has content)" );\n        }\n    }\n    if ( CSARM_gate == 1 \&\& CSARM_lastWin )\n    {\n        static int ( *pLock )( void *, CSARM_ANWB *, void * ) = NULL;\n        static int ( *pUnlock )( void * ) = NULL;\n        if ( !pLock )\n        {\n            void *hAn = dlopen( "libandroid.so", RTLD_NOW | RTLD_GLOBAL );\n            if ( hAn )\n            {\n                pLock = ( int ( * )( void *, CSARM_ANWB *, void * ) )dlsym( hAn, "ANativeWindow_lock" );\n                pUnlock = ( int ( * )( void * ) )dlsym( hAn, "ANativeWindow_unlockAndPost" );\n            }\n        }\n        if ( pLock \&\& pUnlock )\n        {\n            CSARM_ANWB buf;\n            memset( \&buf, 0, sizeof( buf ) );\n            if ( pLock( CSARM_lastWin, \&buf, NULL ) == 0 )\n            {\n                void ( *pGetIV )( unsigned int, int * ) = ( void ( * )( unsigned int, int * ) )dlsym( RTLD_DEFAULT, "gl4es_glGetIntegerv" );\n                void ( *pReadPx )( int, int, int, int, unsigned int, unsigned int, void * ) = ( void ( * )( int, int, int, int, unsigned int, unsigned int, void * ) )dlsym( RTLD_DEFAULT, "glReadPixels" );\n                int vp[4];\n                int rw, rh;\n                vp[0] = vp[1] = vp[2] = vp[3] = 0;\n                if ( pGetIV ) pGetIV( 0x0BA2 /*GL_VIEWPORT*/, vp );\n                /* csARM round 105: fall back to the WINDOW dimensions when\n                 * the viewport is empty - the gl4es default framebuffer is\n                 * the window size in this port, so the full readback is\n                 * exact.  RGBX (fmt 2) windows are accepted too: the copy\n                 * forces alpha to 255, so a garbage alpha byte never leaks. */\n                if ( vp[2] > 0 \&\& vp[3] > 0 ) { rw = vp[2]; rh = vp[3]; }\n                else { rw = buf.width; rh = buf.height; }\n                if ( pReadPx \&\& rw > 0 \&\& rh > 0 \&\& ( buf.format == 1 || buf.format == 2 || buf.format == 4 ) \&\& buf.stride > 0 \&\& buf.bits )\n                {\n                    static unsigned char *rb = NULL;\n                    static int rbW = 0, rbH = 0;\n                    if ( !rb || rbW != rw || rbH != rh )\n                    {\n                        void *n = realloc( rb, (size_t)rw * rh * 4 );\n                        if ( n ) { rb = (unsigned char*)n; rbW = rw; rbH = rh; }\n                    }\n                    if ( rb )\n                    {\n                        int x, y;\n                        int csarmFBO2 = 0;\n                        void ( *pGetIV2 )( unsigned int, int * ) = ( void ( * )( unsigned int, int * ) )dlsym( RTLD_DEFAULT, "gl4es_glGetIntegerv" );\n                        void ( *pBindFB2 )( unsigned int, unsigned int ) = ( void ( * )( unsigned int, unsigned int ) )dlsym( RTLD_DEFAULT, "gl4es_glBindFramebuffer" );\n                        void ( *pGetErr2 )( void ) = ( void ( * )( void ) )dlsym( RTLD_DEFAULT, "glGetError" );\n                        if ( pGetIV2 ) pGetIV2( 0x8CA1, \&csarmFBO2 );\n                        if ( csarmFBO2 == 0 \&\& pBindFB2 ) { pBindFB2( 0x8D40, 0 ); if ( pGetErr2 ) (void)pGetErr2(); }\n                        /* csARM r436: prefer fb0 (the live final frame); fall back to the\n                         * r317-scanned FBO only when fb0 reads black - #478 showed fb0\n                         * live (B=bb0000) while the scanned FBO id=10 served a stale\n                         * red-only frame, freezing the present. */\n                        void ( *pG4RP2 )( int, int, int, int, unsigned int, unsigned int, void * ) = ( void ( * )( int, int, int, int, unsigned int, unsigned int, void * ) )dlsym( RTLD_DEFAULT, "gl4es_glReadPixels" );\n                        int csarmUseFBO = 0;\n                        if ( csarmFBO2 == 0 )\n                        {\n                            unsigned char q0[16];\n                            memset( \&q0[0], 0, sizeof( q0 ) );\n                            if ( pG4RP2 ) pG4RP2( 64, 64, 2, 2, 0x1908, 0x1401, q0 );\n                            if ( !( q0[0] | q0[1] | q0[2] | q0[4] | q0[5] | q0[6] ) \&\& CSARM_lastFBO != 0 \&\& pBindFB2 ) { pBindFB2( 0x8D40, (unsigned int)CSARM_lastFBO ); if ( pGetErr2 ) (void)pGetErr2(); csarmUseFBO = 1; }\n                        }\n                        if ( pG4RP2 ) pG4RP2( 0, 0, rw, rh, 0x1908, 0x1401, rb );\n                        else pReadPx( 0, 0, rw, rh, 0x1908, 0x1401, rb );\n                        if ( csarmUseFBO \&\& pBindFB2 ) { pBindFB2( 0x8D40, 0 ); if ( pGetErr2 ) (void)pGetErr2(); }\n                        for ( y = 0; y < buf.height; y++ )\n                        {\n                            int sy = (int)( (long long)y * rh / buf.height );\n                            const unsigned char *src = rb + (size_t)( rh - 1 - sy ) * rw * 4;\n                            unsigned char *dst = (unsigned char*)buf.bits + (size_t)y * buf.stride * 4;\n                            if ( rw == buf.width \&\& buf.format == 1 )\n                                memcpy( dst, src, (size_t)rw * 4 );\n                            else if ( buf.format == 4 )\n                            {\n                                unsigned short *d5 = (unsigned short *)( (unsigned char *)buf.bits + (size_t)y * buf.stride * 2 );\n                                for ( x = 0; x < buf.width; x++ )\n                                {\n                                    const unsigned char *s = src + (size_t)( (int)( (long long)x * rw / buf.width ) ) * 4;\n                                    d5[x] = (unsigned short)( ( ( (unsigned)s[0] >> 3 ) << 11 ) | ( ( (unsigned)s[1] >> 2 ) << 5 ) | ( (unsigned)s[2] >> 3 ) );\n                                }\n                            }\n                            else\n                                for ( x = 0; x < buf.width; x++ )\n                                {\n                                    const unsigned char *s = src + (size_t)( (int)( (long long)x * rw / buf.width ) ) * 4;\n                                    dst[x*4+0] = s[0]; dst[x*4+1] = s[1]; dst[x*4+2] = s[2]; dst[x*4+3] = 255;\n                                }\n                        }\n                        pUnlock( CSARM_lastWin );\n                        return EGL_TRUE;\n                    }\n                }\n                else if ( ( CSARM_swapCount % 100 ) == 1 )\n                {\n                    CSARM_EGLW_LOG( "blit skip: fmt=%d vp=%dx%d win=%dx%d stride=%d", buf.format, vp[2], vp[3], buf.width, buf.height, buf.stride );\n                }\n                pUnlock( CSARM_lastWin );\n            }\n            else if ( ( CSARM_swapCount % 100 ) == 1 )\n            {\n                CSARM_EGLW_LOG( "blit lock FAILED win=%p (stale holder still present?)", CSARM_lastWin );\n            }\n        }\n    }\n    return egl_eglSwapBuffers(dpy, surface);@' src/egl/egl.c
grep -q "csARM round 105: probe + manual present" src/egl/egl.c || { echo "::error::egl.c r100 swap patch failed"; exit 1; }
grep -c "SwapProbe #" src/egl/egl.c | grep -q "^1$" || { echo "::error::egl.c r100 swap patch double-applied"; exit 1; }
# csARM round 316: export the INTERNAL gl4es_glReadPixels from libGL.so.
# The EGL cmake target already links the GL target (target_link_libraries
# (EGL GL dl)), but gl4es builds with hidden visibility, so the internal
# name never reaches dynsym: #314 failed with "undefined symbol" at link
# and the #315 runtime dlsym(RTLD_DEFAULT) found nothing (g4=0, probe
# stayed on the SwiftShader readback).  One default-visibility attribute
# makes the unique symbol resolvable; SwiftShader can never shadow it.
sed -i 's@void APIENTRY_GL4ES gl4es_glReadPixels(@__attribute__((visibility("default"))) void APIENTRY_GL4ES gl4es_glReadPixels(@' src/gl/texture_read.c
grep -q '__attribute__((visibility("default"))) void APIENTRY_GL4ES gl4es_glReadPixels' src/gl/texture_read.c || { echo "::error::texture_read.c export patch failed"; exit 1; }
# csARM round 320: export the gl4es INTERNAL framebuffer/query entry points.
# #319 proved the engine's FBO pool (246 complete FBOs, ids 10..255) lives
# in THIS context, yet every readback is black and fb=0 in all 48k probes:
# dlsym(RTLD_DEFAULT) resolves glBindFramebuffer / glCheckFramebufferStatus /
# glGetIntegerv to the SWIFTSHADER (GLES) implementation, while the probe
# reads pixels through GL4ES.  Binding in SwiftShader cannot change the
# current gl4es FBO -> gl4es_glReadPixels always reads its empty FB0.
# Export the internal gl4es_* names and resolve those instead: binding,
# status and binding-query then all happen in the SAME object world that
# the readback uses.
sed -i 's@GLenum APIENTRY_GL4ES gl4es_glCheckFramebufferStatus(@__attribute__((visibility("default"))) GLenum APIENTRY_GL4ES gl4es_glCheckFramebufferStatus(@' src/gl/framebuffers.c
grep -q 'visibility("default"))) GLenum APIENTRY_GL4ES gl4es_glCheckFramebufferStatus' src/gl/framebuffers.c || { echo "::error::framebuffers.c status export failed"; exit 1; }
sed -i 's@void APIENTRY_GL4ES gl4es_glBindFramebuffer(@__attribute__((visibility("default"))) void APIENTRY_GL4ES gl4es_glBindFramebuffer(@' src/gl/framebuffers.c
grep -q 'visibility("default"))) void APIENTRY_GL4ES gl4es_glBindFramebuffer' src/gl/framebuffers.c || { echo "::error::framebuffers.c bind export failed"; exit 1; }
sed -i 's@void APIENTRY_GL4ES gl4es_glGetIntegerv(@__attribute__((visibility("default"))) void APIENTRY_GL4ES gl4es_glGetIntegerv(@' src/gl/getter.c
grep -q 'visibility("default"))) void APIENTRY_GL4ES gl4es_glGetIntegerv' src/gl/getter.c || { echo "::error::getter.c getiv export failed"; exit 1; }
# csARM round 321: shader-program lifecycle counters.  #320 proved the
# engine renders EVERY frame (DIP#6.27M, world nv=8417, 4x1024x1024 RT
# viewports, 377k UseProgram calls) but 1886/1886 sampled UseProgram calls
# passed prog=0 - no shader program is ever bound, so every draw fails with
# GL_INVALID_OPERATION and nothing is rendered anywhere (hence 246 empty
# complete FBOs).  Count program creation / linking / binding to find where
# the programs die: cprog# (creates), link# (link requests), uprog# (sampled
# binding ids).
sed -i 's@#include "program.h"@#include "program.h"\n#include <android/log.h> /* csARM r321 */@' src/gl/program.c
grep -q 'android/log.h> /\* csARM r321 \*/' src/gl/program.c || { echo "::error::program.c log include failed"; exit 1; }
sed -i 's@GLuint APIENTRY_GL4ES gl4es_glCreateProgram(void) {@GLuint APIENTRY_GL4ES gl4es_glCreateProgram(void) {\n    { static int csarmN_cprog = 0; if ((++csarmN_cprog <= 200 || (csarmN_cprog % 200) == 0)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "cprog#%d", csarmN_cprog); } /* csARM r321 create counter */@' src/gl/program.c
grep -q 'csarmN_cprog' src/gl/program.c || { echo "::error::program.c create counter failed"; exit 1; }
sed -i 's@void APIENTRY_GL4ES gl4es_glLinkProgram(GLuint program) {@void APIENTRY_GL4ES gl4es_glLinkProgram(GLuint program) {\n    { static int csarmN_link = 0; if ((++csarmN_link <= 200 || (csarmN_link % 200) == 0)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "link#%d prog=%u", csarmN_link, program); } /* csARM r321 link counter */@' src/gl/program.c
grep -q 'csarmN_link' src/gl/program.c || { echo "::error::program.c link counter failed"; exit 1; }
sed -i 's@void APIENTRY_GL4ES gl4es_glUseProgram(GLuint program) {@void APIENTRY_GL4ES gl4es_glUseProgram(GLuint program) {\n    { static int csarmN_uprog = 0; if ((++csarmN_uprog % 500) == 1) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "uprog#%d id=%u", csarmN_uprog, program); } /* csARM r321 useprogram counter */@' src/gl/program.c
grep -q 'csarmN_uprog' src/gl/program.c || { echo "::error::program.c useprogram counter failed"; exit 1; }
# csARM round 322: full shader-pipeline chain counters.  #321 showed
# UseProgram(0) 583k times with <=50 CreateProgram and <=20 links - the
# engine barely creates programs through gl4es.  Trace the whole chain:
# cshd# (CreateShader), cmpl# (CompileShader), att# (AttachShader),
# gpvi# (GetProgramiv queries - does the engine even check LINK_STATUS?),
# and widen cprog#/link# logging to every call up to 200.
sed -i '1i #include <android/log.h> /* csARM r322 */' src/gl/shader.c
grep -q 'android/log.h> /\* csARM r322 \*/' src/gl/shader.c || { echo "::error::shader.c log include failed"; exit 1; }
sed -i 's@GLuint APIENTRY_GL4ES gl4es_glCreateShader(GLenum shaderType) {@GLuint APIENTRY_GL4ES gl4es_glCreateShader(GLenum shaderType) {\n    { static int csarmN_cshd = 0; if ((++csarmN_cshd <= 500 || (csarmN_cshd % 500) == 0)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "cshd#%d type=0x%x", csarmN_cshd, (int)shaderType); } /* csARM r322 create-shader counter */@' src/gl/shader.c
grep -q 'csarmN_cshd' src/gl/shader.c || { echo "::error::shader.c create counter failed"; exit 1; }
sed -i 's@void APIENTRY_GL4ES gl4es_glCompileShader(GLuint shader) {@void APIENTRY_GL4ES gl4es_glCompileShader(GLuint shader) {\n    { static int csarmN_cmpl = 0; if ((++csarmN_cmpl <= 500 || (csarmN_cmpl % 500) == 0)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "cmpl#%d sh=%u", csarmN_cmpl, shader); } /* csARM r322 compile counter */@' src/gl/shader.c
grep -q 'csarmN_cmpl' src/gl/shader.c || { echo "::error::shader.c compile counter failed"; exit 1; }
sed -i 's@void APIENTRY_GL4ES gl4es_glAttachShader(GLuint program, GLuint shader) {@void APIENTRY_GL4ES gl4es_glAttachShader(GLuint program, GLuint shader) {\n    { static int csarmN_att = 0; if ((++csarmN_att <= 500 || (csarmN_att % 500) == 0)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "att#%d prog=%u sh=%u", csarmN_att, program, shader); } /* csARM r322 attach counter */@' src/gl/program.c
grep -q 'csarmN_att' src/gl/program.c || { echo "::error::program.c attach counter failed"; exit 1; }
sed -i 's@void APIENTRY_GL4ES gl4es_glGetProgramiv(GLuint program, GLenum pname, GLint \*params) {@void APIENTRY_GL4ES gl4es_glGetProgramiv(GLuint program, GLenum pname, GLint \*params) {\n    { static int csarmN_gpvi = 0; if ((++csarmN_gpvi <= 100 || (csarmN_gpvi % 100) == 0)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "gpvi#%d prog=%u pname=0x%x", csarmN_gpvi, program, (int)pname); } /* csARM r322 getprogramiv counter */@' src/gl/program.c
grep -q 'csarmN_gpvi' src/gl/program.c || { echo "::error::program.c getprogramiv counter failed"; exit 1; }
# csARM round 323: implement the separate-shader-object entry points.
# #322 verdict: 48 shaders created AND compiled (cshd#48, cmpl#48) but only
# 3 programs / 6 attaches / 3 links - the engine compiles shaders yet never
# assembles them into programs through the classic path.  CS:GO togl (GL
# 3.2+) builds its pipeline through glCreateShaderProgramv, which gl4es
# does not implement, so the engine's shader system silently degrades to
# program 0 (583k UseProgram(0) calls).  Provide glCreateShaderProgramv on
# top of the gl4es API (create+source+compile+attach+link) and
# glProgramParameteri (accept+log), both exported from libGL.so so the
# engine's dlsym lookup finds them.  Every call is logged as cspv#/pparam#.
cat > /tmp/csarm_cspv.c <<'CSARMEOF'
/* csARM r323 separate-shader-object entry points */
GLuint APIENTRY_GL4ES gl4es_glCreateShader(GLenum type);
void APIENTRY_GL4ES gl4es_glShaderSource(GLuint shader, GLsizei count, const GLchar * const *string, const GLint *length);
void APIENTRY_GL4ES gl4es_glCompileShader(GLuint shader);
void APIENTRY_GL4ES gl4es_glAttachShader(GLuint program, GLuint shader);
void APIENTRY_GL4ES gl4es_glLinkProgram(GLuint program);
void APIENTRY_GL4ES gl4es_glGetShaderiv(GLuint shader, GLenum pname, GLint *params);
GLuint APIENTRY_GL4ES gl4es_glCreateProgram(void);

__attribute__((visibility("default"))) GLuint glCreateShaderProgramv(GLenum type, GLsizei count, const GLchar **strings) {
    static int csarmN_cspv = 0;
    int csarmN_n = ++csarmN_cspv;
    __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "cspv#%d type=0x%x count=%d", csarmN_n, (int)type, count);
    GLuint csarm_sh = gl4es_glCreateShader(type);
    gl4es_glShaderSource(csarm_sh, count, strings, NULL);
    gl4es_glCompileShader(csarm_sh);
    GLuint csarm_pr = gl4es_glCreateProgram();
    gl4es_glAttachShader(csarm_pr, csarm_sh);
    gl4es_glLinkProgram(csarm_pr);
    GLint csarm_ok = 0;
    gl4es_glGetShaderiv(csarm_sh, 0x8B81 /*COMPILE_STATUS*/, &csarm_ok);
    if (!csarm_ok) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "cspv#%d FAILED compile", csarmN_n);
    return csarm_pr;
}

__attribute__((visibility("default"))) void glProgramParameteri(GLuint program, GLenum pname, GLint value) {
    static int csarmN_ppi = 0;
    if ((++csarmN_ppi <= 100 || (csarmN_ppi % 100) == 0)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "pparam#%d prog=%u pname=0x%x val=%d", csarmN_ppi, program, (int)pname, value);
}
CSARMEOF
cat /tmp/csarm_cspv.c >> src/gl/program.c
grep -q 'glCreateShaderProgramv' src/gl/program.c || { echo "::error::program.c cspv append failed"; exit 1; }
# csARM r323b: log what GL the engine SEES (first queries per pname).
sed -i '1i #include <android/log.h> /* csARM r323 */' src/gl/getter.c
grep -q 'android/log.h> /\* csARM r323 \*/' src/gl/getter.c || { echo "::error::getter.c log include failed"; exit 1; }
sed -i 's@const GLubyte\* APIENTRY_GL4ES gl4es_glGetString(GLenum name) {@const GLubyte\* APIENTRY_GL4ES gl4es_glGetString(GLenum name) {\n    { static int csarmN_gstr = 0; if ((++csarmN_gstr <= 12) \&\& name != 0x1F00) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "getstr#%d name=0x%x", csarmN_gstr, (int)name); } /* csARM r323 */@' src/gl/getter.c
grep -q 'csarmN_gstr' src/gl/getter.c || { echo "::error::getter.c getstring counter failed"; exit 1; }
# csARM round 324: find out WHAT the engine asks for and what it cannot get.
# #323 verdict: cspv#=0 - the engine never resolved our exported
# glCreateShaderProgramv through ANY channel, so it likely never asks for it
# at all (UseProgram(0) 583k calls continue).  The real gap list must come
# from gl4es_GetProcAddress itself: it returns NULL for unknown names and
# its LOGD notice never reaches logcat.  Add: eproc# - log the first 60
# names asked through eglGetProcAddress; gpnf# - log the first 100 names
# that gl4es_GetProcAddress CANNOT resolve (the exact missing-function
# list); and register glCreateShaderProgramv / glProgramParameteri in the
# lookup table so any channel finds them.
sed -i '1i #include <android/log.h> /* csARM r324 */\n#include <string.h>' src/gl/gl_lookup.c
grep -q 'android/log.h> /\* csARM r324 \*/' src/gl/gl_lookup.c || { echo "::error::gl_lookup.c log include failed"; exit 1; }
sed -i '1i #include <android/log.h> /* csARM r324 */' src/egl/lookup.c
grep -q 'android/log.h> /\* csARM r324 \*/' src/egl/lookup.c || { echo "::error::lookup.c log include failed"; exit 1; }
sed -i 's@    return gl4es_GetProcAddress(name);@    { static int csarmN_eproc = 0; if ((++csarmN_eproc <= 60) \&\& name) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "eproc#%d name=%s", csarmN_eproc, name); } /* csARM r324 */\n    return gl4es_GetProcAddress(name);@' src/egl/lookup.c
grep -q 'csarmN_eproc' src/egl/lookup.c || { echo "::error::lookup.c eproc counter failed"; exit 1; }
sed -i 's@    return NULL;@    { static int csarmN_gpnf = 0; if ((++csarmN_gpnf <= 100) \&\& name) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "gpnf#%d name=%s", csarmN_gpnf, name); } /* csARM r324 */\n    extern GLuint glCreateShaderProgramv(GLenum type, GLsizei count, const GLchar **strings);\n    extern void glProgramParameteri(GLuint program, GLenum pname, GLint value);\n    if (name \&\& (strcmp(name, "glCreateShaderProgramv") == 0)) return (void *)glCreateShaderProgramv; /* csARM r324 */\n    if (name \&\& (strcmp(name, "glProgramParameteri") == 0)) return (void *)glProgramParameteri; /* csARM r324 */\n    return NULL;@' src/gl/gl_lookup.c
grep -q 'csarmN_gpnf' src/gl/gl_lookup.c || { echo "::error::gl_lookup.c gpnf counter failed"; exit 1; }
grep -q 'glCreateShaderProgramv' src/gl/gl_lookup.c || { echo "::error::gl_lookup.c cspv table failed"; exit 1; }
sed -i '1i #include <android/log.h> /* csARM r325 */' src/gl/shaderconv.c
grep -q 'android/log.h> /\* csARM r325 \*/' src/gl/shaderconv.c || { echo "::error::shaderconv.c log include failed"; exit 1; }
sed -i 's@  // Some drivers have troubles with @\n  /* csARM r325: shadow-sampler conversion. #324 proved all resolve channels\n     are clean (gpnf#=0, eproc#=0) and the engine links libGL.so directly;\n     the 3 failed shaders (fail#1-3: sampler2DShadow = reserved word in\n     SwiftShader ES1) block the world shader pairs (cprog#3 of 48 shaders).\n     Replace shadow samplers with plain samplers and shadow2D calls with\n     wrapper functions so every shader compiles. */\n  if(gl4es_find_string(Tmp, "sampler2DShadowARB"))\n      Tmp = gl4es_inplace_replace(Tmp, \&tmpsize, "sampler2DShadowARB", "sampler2D");\n  if(gl4es_find_string(Tmp, "sampler2DShadow")) {\n      static int csarmN_sconv = 0;\n      if ((++csarmN_sconv <= 60)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "sconv#%d s2DShadow->s2D", csarmN_sconv);\n      Tmp = gl4es_inplace_replace(Tmp, \&tmpsize, "sampler2DShadow", "sampler2D");\n  }\n  if(gl4es_find_string(Tmp, "sampler1DShadow"))\n      Tmp = gl4es_inplace_replace(Tmp, \&tmpsize, "sampler1DShadow", "sampler2D");\n  if(gl4es_find_string(Tmp, "samplerCubeShadow"))\n      Tmp = gl4es_inplace_replace(Tmp, \&tmpsize, "samplerCubeShadow", "samplerCube");\n  if(gl4es_find_string(Tmp, "shadow2DProj(")) {\n      static int csarmN_sconvP = 0;\n      if ((++csarmN_sconvP <= 60)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "sconv#%d sh2DProj->wrapper", csarmN_sconvP);\n      Tmp = gl4es_inplace_replace(Tmp, \&tmpsize, "shadow2DProj(", "_gl4es_shadow2DProj(");\n      Tmp = gl4es_inplace_insert(gl4es_getline(Tmp, headline), "\\nvec4 _gl4es_shadow2DProj(sampler2D s, vec4 p) { return texture2DProj(s, p); }\\n", Tmp, \&tmpsize);\n  }\n  if(gl4es_find_string(Tmp, "shadow2D(")) {\n      static int csarmN_sconv2 = 0;\n      if ((++csarmN_sconv2 <= 60)) __android_log_print(ANDROID_LOG_INFO, "CSARM_GL4P", "sconv#%d sh2D->wrapper", csarmN_sconv2);\n      Tmp = gl4es_inplace_replace(Tmp, \&tmpsize, "shadow2D(", "_gl4es_shadow2D(");\n      Tmp = gl4es_inplace_insert(gl4es_getline(Tmp, headline), "\\nvec4 _gl4es_shadow2D(sampler2D s, vec3 p) { return texture2D(s, p.xy); }\\n", Tmp, \&tmpsize);\n  }\n  // Some drivers have troubles with @' src/gl/shaderconv.c
grep -q 'csARM r325: shadow-sampler conversion' src/gl/shaderconv.c || { echo "::error::shaderconv.c shadow conv failed"; exit 1; }
grep -q 'csarmN_sconv' src/gl/shaderconv.c || { echo "::error::shaderconv.c sconv counter failed"; exit 1; }
# csARM round 100a: the EGL wrapper ships with SONAME "libEGL.so" (file
# libEGL.so, copied to libEGLgl4es.so).  CMake derives SONAME from the
# output file name, so SUFFIX ".so" (was ".so.1") bakes soname=libEGL.so:
# the engine's own dlopen("libEGL.so") then soname-matches the ALREADY
# RESIDENT wrapper (csarm_main round 100 preload) instead of resolving
# the system goldfish EGL.
sed -i 's@set_target_properties(EGL PROPERTIES SUFFIX ".so.1")@set_target_properties(EGL PROPERTIES SUFFIX ".so")@' src/CMakeLists.txt
grep -q 'EGL PROPERTIES SUFFIX ".so")' src/CMakeLists.txt || { echo "::error::CMakeLists r100 soname patch failed"; exit 1; }
# loader.c (compiled into libGL.so): same macro + open_lib/load_libs
sed -i 's@#include "loader.h"@#include "loader.h"\n\n#if defined(ANDROID) || defined(__ANDROID__)\n#include <android/log.h>\n/* csARM round 75: EGL-chain instrumentation (see ci.yml) */\n#define CSARM_EGLW_LOG(...) __android_log_print(ANDROID_LOG_INFO, "CSARM_EGLW", __VA_ARGS__)\n#else\n#define CSARM_EGLW_LOG(...) do {} while (0)\n#endif@' src/gl/loader.c
grep -q "CSARM_EGLW_LOG" src/gl/loader.c || { echo "::error::loader.c log macro patch failed"; exit 1; }
sed -i 's@            strncpy(path_name, override, PATH_MAX);@            strncpy(path_name, override, PATH_MAX);\n            CSARM_EGLW_LOG("open_lib override OK: %s lib=%p", path_name, lib);@' src/gl/loader.c
grep -q "open_lib override OK" src/gl/loader.c || { echo "::error::loader.c override patch failed"; exit 1; }
sed -i 's@                if ((lib = dlopen(path_name, flags))) {@                if ((lib = dlopen(path_name, flags))) {\n                    CSARM_EGLW_LOG("open_lib search OK: %s lib=%p", path_name, lib);@' src/gl/loader.c
grep -q "open_lib search OK" src/gl/loader.c || { echo "::error::loader.c search patch failed"; exit 1; }
sed -i 's@^    return lib;@    CSARM_EGLW_LOG("open_lib done lib=%p", lib);\n    return lib;@' src/gl/loader.c
grep -q "open_lib done lib=" src/gl/loader.c || { echo "::error::loader.c tail patch failed"; exit 1; }
sed -i 's@    gles = open_lib((globals4es.es==1)?gles_lib:gles2_lib, gles_override);@    CSARM_EGLW_LOG("load_libs gles override=%s", gles_override ? gles_override : "(unset)");\n    gles = open_lib((globals4es.es==1)?gles_lib:gles2_lib, gles_override);@' src/gl/loader.c
grep -q "load_libs gles override" src/gl/loader.c || { echo "::error::loader.c gles pin patch failed"; exit 1; }
sed -i 's@    egl = open_lib(egl_lib, egl_override);@    CSARM_EGLW_LOG("load_libs egl override=%s", egl_override ? egl_override : "(unset)");\n    egl = open_lib(egl_lib, egl_override);@' src/gl/loader.c
grep -q "load_libs egl override" src/gl/loader.c || { echo "::error::loader.c egl pin patch failed"; exit 1; }
# ninja resolution: prefer a real ELF binary — a script named "ninja" earlier
# on PATH (dev stubs) prints a version but cannot build anything.
pick_ninja() {
  local c
  for c in ${NINJA:-} /usr/bin/ninja /usr/local/bin/ninja /usr/bin/ninja-build \
           "$(command -v ninja-build 2>/dev/null || true)" "$(command -v ninja 2>/dev/null || true)"; do
    [ -n "$c" ] && [ -x "$c" ] || continue
    [ "$(head -c 2 "$c")" = "#!" ] && continue      # script, not ninja
    "$c" --version 2>/dev/null | grep -qE '^[0-9]+\.[0-9]+' && { echo "$c"; return 0; }
  done
  return 1
}
NINJA=$(pick_ninja) || { echo "::error::no working ninja binary (set NINJA=/path/to/ninja)"; exit 1; }
echo "ninja: $NINJA ($("$NINJA" --version))"
[ "${FORCE:-0}" = "1" ] && rm -rf out
# round 75 fixup: -llog must be on EVERY target link line — the
# CSARM_EGLW_LOG instrumentation calls __android_log_print from
# BOTH the GL target (loader.c) and the EGL wrapper (egl.c), but
# USE_ANDROID_LOG is OFF in gl4es's default config so its own
# ${log-lib} link (src/CMakeLists.txt) never fires (run #222:
# ld.lld undefined __android_log_print from open_lib, both ABIs).
cmake -S . -B out -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$NINJA" \
  -DCMAKE_TOOLCHAIN_FILE="$NDKROOT/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=${ABI} -DANDROID_PLATFORM=android-24 \
# gl4es declares cmake_minimum_required(VERSION 2.8.12...3.10) —
# CMake 4.x (runner image since 2026-11) needs POLICY_VERSION_MINIMUM
# to configure at all; matters on every cache miss of gl4es-libs.
# NOTE: keep this comment ABOVE the cmake invocation — a '#' inside
# a backslash continuation truncates the command (round 75 fixup).
cmake -S . -B out -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$NINJA" \
  -DCMAKE_TOOLCHAIN_FILE="$NDKROOT/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=${ABI} -DANDROID_PLATFORM=android-24 \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_C_STANDARD_LIBRARIES="-lm -llog" \
  -DEGL_WRAPPER=ON -DGLX_STUBS=ON
cmake --build out --parallel $(nproc)
# NB: stay inside gl4es/ is fine — B is absolute (run #196: the cp
# landed in gl4es/bundle/ and the artifact uploaded empty)
found=$(find out lib -name "libGL.so*" 2>/dev/null | head -1)
[ -n "$found" ] || { echo "::error::gl4es libGL.so not produced"; find . -name "*.so*" | head; exit 1; }
mkdir -p "$B"
cp "$found" "$B/libGL.so"
# round 65: the EGL wrapper (cmake target "EGL" -> libEGL.so) ships
# as libEGLgl4es.so - SDL pins it via SDL_VIDEO_EGL_DRIVER (absolute
# path) so SDL creates the desktop-GL context THROUGH gl4es; a live
# gl4es context is what togl/GLM device creation requires (run #207:
# contextless gl4es returned 0 from glCheckFramebufferStatusEXT and
# the FBO gate int3'd).  Renamed to avoid clashing with the bundled
# SwiftShader libEGL.so in lib/<abi>/.
foundegl=$(find out lib -name "libEGL.so*" 2>/dev/null | head -1)
[ -n "$foundegl" ] || { echo "::error::gl4es EGL wrapper not produced (EGL_WRAPPER=ON)"; find . -name "*.so*" | head; exit 1; }
cp "$foundegl" "$B/libEGLgl4es.so"
ls -la "$B"
$NDKROOT/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf -W --dyn-syms "$B/libGL.so" | grep -c "glGenFramebuffersEXT\|glShaderSource" || true
  )
done
ls -la "$R"/thirdparty/gl4es-*/lib*.so
