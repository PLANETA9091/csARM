package com.csarm.port;

import android.content.Context;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.TextView;

import org.libsdl.app.SDLActivity;

/**
 * csARM mobile touch layer (round 357).
 *
 * Sits on top of the SDL surface inside CSARMActivity:
 *   - left thumb: virtual joystick -> W/A/S/D through SDLActivity.onNativeKeyDown
 *   - right thumb: look (relative mouse deltas injected through the
 *     SDL2Mobile_SendMouseDelta bridge), short tap = fire (mouse button 1)
 *   - buttons: fire/jump/duck/use/reload/walk/switch/flashlight/slots/tab/esc
 *     mapped to console-bound keys in assets/cstrike/cfg/autoexec.cfg
 *
 * The layer swallows the touches it consumes, so SDL never sees stray
 * absolute-position touch-to-mouse events from gameplay input.
 */
public class TouchOverlay extends FrameLayout {

    // Android keycodes matching the autoexec.cfg binds (mobile key set)
    private static final int K_W = 51, K_A = 29, K_S = 47, K_D = 32;   // joystick
    private static final int K_JUMP = 43;      // o +jump
    private static final int K_DUCK = 37;      // i +duck
    private static final int K_USE = 49;       // u +use
    private static final int K_RELOAD = 53;    // y +reload
    private static final int K_WALK = 36;      // h +speed
    private static final int K_NEXT = 38;      // j invnext
    private static final int K_PREV = 39;      // k invprev
    private static final int K_FLASH = 42;     // n impulse 100
    private static final int K_SLOT1 = 30;     // b slot1
    private static final int K_SLOT2 = 41;     // m slot2
    private static final int K_SLOT3 = 50;     // v slot3
    private static final int K_TAB = 61;       // +showscores
    private static final int K_ESC = 111;      // pause menu
    private static final int K_CONSOLE = 68;   // ` toggleconsole

    static {
        // libmain.so carries the JNI bridge (already loaded by SDLActivity's
        // static init; the explicit load is idempotent)
        try { System.loadLibrary("main"); } catch (Throwable ignored) {}
    }

    private static native void nativeMouseDelta(float dx, float dy);
    private static native void nativeMouseButton(int state, int button);

    private final float dp;
    private float lookScale = 1.8f;

    // joystick state
    private View joyBase, joyKnob;
    private float joyCX, joyCY;
    private static final float JOY_R = 1f; // set in dp below
    private int joyPointer = -1;
    private int joyDir = -1;               // bitmask: 1=W 2=S 4=A 8=D
    private static final float JOY_RADIUS_DP = 64f;

    // look pointer
    private int lookPointer = -1;
    private float lookLastX, lookLastY;
    private long lookDownTime;
    private float lookDownX, lookDownY;

    private int firePointer = -1;          // fire button uses its own listener

    public TouchOverlay(Context c) {
        super(c);
        dp = c.getResources().getDisplayMetrics().density;
        setClipChildren(false);
        buildUi();
    }

    public void setLookScale(float s) { lookScale = s; }

    // ------------------------------------------------------------------ ui
    private TextView mkBtn(String text, float sizeDp, int gravity, int mx, int my,
                           View.OnTouchListener l) {
        TextView b = new TextView(getContext());
        b.setText(text);
        b.setTextColor(Color.WHITE);
        b.setTextSize(13f);
        b.setGravity(Gravity.CENTER);
        GradientDrawable g = new GradientDrawable();
        g.setShape(GradientDrawable.OVAL);
        g.setColor(0x59505a66);
        g.setStroke(2, 0x80e6a33e);
        b.setBackground(g);
        int px = (int) (sizeDp * dp);
        FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(px, px, gravity);
        lp.leftMargin = mx;
        lp.topMargin = my;
        addView(b, lp);
        b.setOnTouchListener(l);
        return b;
    }

    private View.OnTouchListener keyTouch(final int keycode) {
        return new View.OnTouchListener() {
            public boolean onTouch(View v, MotionEvent ev) {
                switch (ev.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        SDLActivity.onNativeKeyDown(keycode);
                        v.setAlpha(0.75f);
                        return true;
                    case MotionEvent.ACTION_UP:
                    case MotionEvent.ACTION_CANCEL:
                        SDLActivity.onNativeKeyUp(keycode);
                        v.setAlpha(1f);
                        return true;
                }
                return false;
            }
        };
    }

    private View.OnTouchListener mouseTouch(final int button) {
        return new View.OnTouchListener() {
            public boolean onTouch(View v, MotionEvent ev) {
                switch (ev.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        nativeMouseButton(1, button);
                        v.setAlpha(0.75f);
                        return true;
                    case MotionEvent.ACTION_UP:
                    case MotionEvent.ACTION_CANCEL:
                        nativeMouseButton(0, button);
                        v.setAlpha(1f);
                        return true;
                }
                return false;
            }
        };
    }

    private void buildUi() {
        // ---- joystick (left-bottom) ----
        joyBase = new View(getContext());
        GradientDrawable base = new GradientDrawable();
        base.setShape(GradientDrawable.OVAL);
        base.setColor(0x2e505a66);
        base.setStroke(2, 0x66e6a33e);
        joyBase.setBackground(base);
        int r = (int) (JOY_RADIUS_DP * dp * 2);
        FrameLayout.LayoutParams jlp = new FrameLayout.LayoutParams(r, r,
                Gravity.BOTTOM | Gravity.LEFT);
        jlp.leftMargin = (int) (28 * dp);
        jlp.bottomMargin = (int) (28 * dp);
        addView(joyBase, jlp);
        joyKnob = new View(getContext());
        GradientDrawable knob = new GradientDrawable();
        knob.setShape(GradientDrawable.OVAL);
        knob.setColor(0x99e6a33e);
        joyKnob.setBackground(knob);
        int k = (int) (44 * dp);
        addView(joyKnob, new FrameLayout.LayoutParams(k, k));
        joyKnob.setVisibility(INVISIBLE);
        joyBase.setOnTouchListener(new View.OnTouchListener() {
            public boolean onTouch(View v, MotionEvent ev) {
                onJoy(ev);
                return true;
            }
        });

        // ---- fire (big, right-bottom) ----
        mkBtn("FIRE", 84, Gravity.BOTTOM | Gravity.RIGHT, 0, (int) (18 * dp),
                mouseTouch(1)).setAlpha(0.92f);
        // ---- jump / duck ----
        mkBtn("JUMP", 60, Gravity.BOTTOM | Gravity.RIGHT, (int) (96 * dp), (int) (30 * dp),
                keyTouch(K_JUMP));
        mkBtn("DUCK", 60, Gravity.BOTTOM | Gravity.RIGHT, (int) (166 * dp), (int) (12 * dp),
                keyTouch(K_DUCK));
        // ---- reload / use / walk ----
        mkBtn("RLD", 52, Gravity.BOTTOM | Gravity.RIGHT, (int) (96 * dp), (int) (96 * dp),
                keyTouch(K_RELOAD));
        mkBtn("USE", 52, Gravity.BOTTOM | Gravity.RIGHT, (int) (158 * dp), (int) (74 * dp),
                keyTouch(K_USE));
        mkBtn("WALK", 52, Gravity.BOTTOM | Gravity.RIGHT, (int) (214 * dp), (int) (28 * dp),
                keyTouch(K_WALK));
        // ---- weapon switch / slots ----
        mkBtn("INV", 48, Gravity.BOTTOM | Gravity.RIGHT, (int) (170 * dp), (int) (132 * dp),
                keyTouch(K_NEXT));
        mkBtn("PRV", 48, Gravity.BOTTOM | Gravity.RIGHT, (int) (220 * dp), (int) (92 * dp),
                keyTouch(K_PREV));
        mkBtn("1", 44, Gravity.TOP | Gravity.CENTER_HORIZONTAL, (int) (-110 * dp), (int) (6 * dp),
                keyTouch(K_SLOT1));
        mkBtn("2", 44, Gravity.TOP | Gravity.CENTER_HORIZONTAL, (int) (-60 * dp), (int) (6 * dp),
                keyTouch(K_SLOT2));
        mkBtn("3", 44, Gravity.TOP | Gravity.CENTER_HORIZONTAL, (int) (-10 * dp), (int) (6 * dp),
                keyTouch(K_SLOT3));
        // ---- flashlight / scoreboard / pause / console ----
        mkBtn("LAMP", 44, Gravity.TOP | Gravity.LEFT, (int) (8 * dp), (int) (8 * dp),
                keyTouch(K_FLASH));
        mkBtn("TAB", 44, Gravity.TOP | Gravity.RIGHT, (int) (8 * dp), (int) (8 * dp),
                keyTouch(K_TAB));
        mkBtn("ESC", 44, Gravity.TOP | Gravity.RIGHT, (int) (58 * dp), (int) (8 * dp),
                keyTouch(K_ESC));
        mkBtn("~", 44, Gravity.TOP | Gravity.RIGHT, (int) (108 * dp), (int) (8 * dp),
                keyTouch(K_CONSOLE));
    }

    // ---------------------------------------------------------- joystick
    private void onJoy(MotionEvent ev) {
        switch (ev.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN: {
                int idx = ev.getActionIndex();
                if (joyPointer != -1) return;
                joyPointer = ev.getPointerId(idx);
                joyCX = ev.getX(idx);
                joyCY = ev.getY(idx);
                joyKnob.setVisibility(VISIBLE);
                positionKnob(joyCX, joyCY);
                updateDir(0, 0);
                return;
            }
            case MotionEvent.ACTION_MOVE: {
                if (joyPointer == -1) return;
                int i = ev.findPointerIndex(joyPointer);
                if (i < 0) return;
                updateDir(ev.getX(i) - joyCX, ev.getY(i) - joyCY);
                return;
            }
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP:
            case MotionEvent.ACTION_CANCEL: {
                if (joyPointer == -1) return;
                joyPointer = -1;
                joyKnob.setVisibility(INVISIBLE);
                updateDir(0, 0);
                return;
            }
        }
    }

    private void positionKnob(float x, float y) {
        FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) joyKnob.getLayoutParams();
        int baseL = joyBase.getLeft(), baseT = joyBase.getTop();
        lp.leftMargin = baseL + (int) x - joyKnob.getMeasuredWidth() / 2;
        lp.topMargin = baseT + (int) y - joyKnob.getMeasuredHeight() / 2;
        joyKnob.setLayoutParams(lp);
    }

    private void updateDir(float dx, float dy) {
        float rad = JOY_RADIUS_DP * dp;
        float len = (float) Math.hypot(dx, dy);
        int mask = 0;
        if (len > rad * 0.22f) {
            float ang = (float) Math.toDegrees(Math.atan2(dy, dx)); // -180..180
            if (ang >= -157.5f && ang < -22.5f) mask |= 1;           // W (up)
            if (ang > 22.5f && ang < 157.5f) mask |= 2;              // S (down)
            if (ang >= -112.5f && ang <= 67.5f && len > 0 && dx > rad * 0.18f) mask |= 8; // D
            if (dx < -rad * 0.18f) mask |= 4;                        // A
            // refine: left/right by angle quadrant too
            if (ang > -67.5f && ang < 67.5f) mask |= 8;              // right
            if (ang < -112.5f || ang > 112.5f) mask |= 4;            // left
        }
        if (mask != joyDir) {
            // release removed directions
            if ((joyDir & 1) != 0 && (mask & 1) == 0) SDLActivity.onNativeKeyUp(K_W);
            if ((joyDir & 2) != 0 && (mask & 2) == 0) SDLActivity.onNativeKeyUp(K_S);
            if ((joyDir & 4) != 0 && (mask & 4) == 0) SDLActivity.onNativeKeyUp(K_A);
            if ((joyDir & 8) != 0 && (mask & 8) == 0) SDLActivity.onNativeKeyUp(K_D);
            // press new
            if ((mask & 1) != 0 && (joyDir & 1) == 0) SDLActivity.onNativeKeyDown(K_W);
            if ((mask & 2) != 0 && (joyDir & 2) == 0) SDLActivity.onNativeKeyDown(K_S);
            if ((mask & 4) != 0 && (joyDir & 4) == 0) SDLActivity.onNativeKeyDown(K_A);
            if ((mask & 8) != 0 && (joyDir & 8) == 0) SDLActivity.onNativeKeyDown(K_D);
            joyDir = mask;
        }
        if (joyPointer != -1) positionKnob(joyCX + dx, joyCY + dy);
    }

    // ---------------------------------------------------------- look/tap
    @Override
    public boolean onTouchEvent(MotionEvent ev) {
        switch (ev.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
            case MotionEvent.ACTION_POINTER_DOWN: {
                int idx = ev.getActionIndex();
                if (ev.getX(idx) < getWidth() * 0.42f && joyPointer == -1) {
                    // left side fallback joystick zone (when not starting on base)
                    joyPointer = ev.getPointerId(idx);
                    joyCX = ev.getX(idx);
                    joyCY = ev.getY(idx);
                    joyKnob.setVisibility(VISIBLE);
                    positionKnob(joyCX, joyCY);
                    updateDir(0, 0);
                    return true;
                }
                if (lookPointer == -1) {
                    lookPointer = ev.getPointerId(idx);
                    lookLastX = lookDownX = ev.getX(idx);
                    lookLastY = lookDownY = ev.getY(idx);
                    lookDownTime = System.currentTimeMillis();
                    return true;
                }
                return true;
            }
            case MotionEvent.ACTION_MOVE: {
                if (joyPointer != -1) {
                    int j = ev.findPointerIndex(joyPointer);
                    if (j >= 0) updateDir(ev.getX(j) - joyCX, ev.getY(j) - joyCY);
                }
                if (lookPointer != -1) {
                    int i = ev.findPointerIndex(lookPointer);
                    if (i >= 0) {
                        float x = ev.getX(i), y = ev.getY(i);
                        nativeMouseDelta((x - lookLastX) * lookScale,
                                         (y - lookLastY) * lookScale);
                        lookLastX = x; lookLastY = y;
                    }
                }
                return true;
            }
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_POINTER_UP: {
                int idx = ev.getActionIndex();
                int pid = ev.getPointerId(idx);
                if (pid == lookPointer) {
                    lookPointer = -1;
                    // short tap without movement = fire one shot
                    long dt = System.currentTimeMillis() - lookDownTime;
                    float dist = (float) Math.hypot(ev.getX(idx) - lookDownX,
                                                    ev.getY(idx) - lookDownY);
                    if (dt < 180 && dist < 14 * dp) {
                        nativeMouseButton(1, 1);
                        nativeMouseButton(0, 1);
                    }
                    return true;
                }
                if (pid == joyPointer) {
                    joyPointer = -1;
                    joyKnob.setVisibility(INVISIBLE);
                    updateDir(0, 0);
                    return true;
                }
                return true;
            }
            case MotionEvent.ACTION_CANCEL: {
                if (lookPointer != -1) lookPointer = -1;
                if (joyPointer != -1) { joyPointer = -1; joyKnob.setVisibility(INVISIBLE); updateDir(0, 0); }
                return true;
            }
        }
        return true;
    }

    @Override
    protected void onLayout(boolean changed, int l, int t, int r, int b) {
        super.onLayout(changed, l, t, r, b);
        if (joyKnob.getVisibility() == VISIBLE) positionKnob(joyCX, joyCY);
    }
}
