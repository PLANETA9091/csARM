package com.csarm.port;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.os.Bundle;
import android.util.Log;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.ConsoleMessage;
import android.webkit.WebChromeClient;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.TextView;
import android.widget.Toast;

import java.io.File;

/**
 * csARM launcher (round 357): the REAL CS:GO Panorama main menu.
 *
 * assets/panorama_menu/ is built by scripts/pano_menu_build.py from the
 * original Panorama sources (TrevenT/CSGOPanorama code.pbin dumps): the
 * original csgostyles.css / mainmenu.css are translated to web CSS and the
 * original icons (csgologo.svg, play_circle.svg, ...) are shipped from the
 * depot. The WebView hosts that page; button clicks bridge into Android and
 * start CSARMActivity with the engine args.
 *
 * Logcat contract: CSARM_MENU / CSARM_MENU_FAIL / CSARM_LAUNCH.
 */
public class MenuActivity extends Activity {

    static final String TAG = "CSARM";
    WebView web;
    FrameLayout root;

    @Override
    @SuppressLint("SetJavaScriptEnabled")
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);

        root = new FrameLayout(this);
        root.setBackgroundColor(Color.parseColor("#10131a"));

        boolean ok = false;
        try {
            web = new WebView(this);
            web.getSettings().setJavaScriptEnabled(true);
            web.getSettings().setAllowFileAccess(true);
            web.getSettings().setDomStorageEnabled(true);
            web.setBackgroundColor(Color.parseColor("#10131a"));
            web.setWebChromeClient(new WebChromeClient() {
                @Override
                public boolean onConsoleMessage(ConsoleMessage m) {
                    Log.i(TAG, "CSARM_MENU js: " + m.message());
                    return true;
                }
            });
            web.setWebViewClient(new WebViewClient() {
                @Override
                public void onReceivedError(WebView v, int code, String desc, String url) {
                    Log.e(TAG, "CSARM_MENU_FAIL webview " + code + " " + desc);
                    showFallback();
                }
            });
            web.addJavascriptInterface(new Bridge(), "Android");
            root.addView(web, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
            web.loadUrl("file:///android_asset/panorama_menu/index.html");
            ok = true;
            Log.i(TAG, "CSARM_MENU panorama page loading");
        } catch (Throwable t) {
            Log.e(TAG, "CSARM_MENU_FAIL " + t);
            showFallback();
        }
        setContentView(root);
    }

    /** Plain launcher buttons if the WebView menu cannot load. */
    void showFallback() {
        runOnUiThread(new Runnable() { public void run() {
            TextView t = new TextView(MenuActivity.this);
            t.setText("csARM\n\nCS:GO legacy 1.38.8.1 — Android port\nPanorama UI failed to load; use the launcher:");
            t.setTextColor(Color.WHITE);
            t.setTextSize(15f);
            t.setGravity(Gravity.CENTER);
            FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            lp.gravity = Gravity.CENTER;
            root.addView(t, lp);
            Button b = new Button(MenuActivity.this);
            b.setText("PLAY de_mirage (bots)");
            b.setOnClickListener(new View.OnClickListener() { public void onClick(View v) {
                startMatch("de_mirage", 6, 2.5f, 1.8f);
            }});
            FrameLayout.LayoutParams lp2 = new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            lp2.gravity = Gravity.CENTER;
            lp2.topMargin = 200;
            root.addView(b, lp2);
        }});
    }

    /** JS bridge: window.Android.* */
    class Bridge {
        @android.webkit.JavascriptInterface
        public void selectMap(String map) {
            Log.i(TAG, "CSARM_LAUNCH select " + map);
            Toast.makeText(MenuActivity.this, map, Toast.LENGTH_SHORT).show();
        }

        @android.webkit.JavascriptInterface
        public void startMatch(final String map, final int bots, final float sens, final float look) {
            MenuActivity.this.startMatch(map, bots, sens, look);
        }

        @android.webkit.JavascriptInterface
        public void saveOptions(final String res, final int fps, final float sens, final float look) {
            Log.i(TAG, "CSARM_LAUNCH options " + res + " fps=" + fps);
            SharedPreferences p = getSharedPreferences("csarm", MODE_PRIVATE);
            String[] wh = res.split("x");
            try {
                p.edit().putInt("w", Integer.parseInt(wh[0]))
                         .putInt("h", Integer.parseInt(wh[1]))
                         .putInt("fps", fps)
                         .putFloat("sens", sens).putFloat("look", look).apply();
            } catch (Exception ignored) {}
            runOnUiThread(new Runnable() { public void run() {
                Toast.makeText(MenuActivity.this,
                    "Saved: " + res + " fps " + fps, Toast.LENGTH_SHORT).show();
            }});
        }

        @android.webkit.JavascriptInterface
        public void toggleConsole() {
            launch("-novid -windowed -w 1280 -h 720 -nobreakpad -nojoy -console"
                    + " -shadersondemand -no_scaleform_menu_on_boot"
                    + " -basedir " + getFilesDir().getAbsolutePath() + " -game cstrike"
                    + " +host_thread_mode 2 +mat_queue_mode 2 +cl_threaded_bone_setup 1"
                    + " +fps_max 60 +sv_lan 1");
        }

        @android.webkit.JavascriptInterface
        public void quitGame() {
            runOnUiThread(new Runnable() { public void run() {
                finishAffinity();
            }});
        }

        @android.webkit.JavascriptInterface
        public void menuReady() {
            Log.i(TAG, "CSARM_MENU ready");
        }
    }

    void startMatch(String map, int bots, float sens, float look) {
        Log.i(TAG, "CSARM_LAUNCH start " + map + " bots=" + bots + " sens=" + sens);
        SharedPreferences p = getSharedPreferences("csarm", MODE_PRIVATE);
        p.edit().putFloat("sens", sens).putFloat("look", look).apply();
        launch("-novid -windowed -w " + p.getInt("w", 1280) + " -h " + p.getInt("h", 720)
                + " -nobreakpad -nojoy -shadersondemand -no_scaleform_menu_on_boot"
                + " -basedir " + getFilesDir().getAbsolutePath()
                + " -game cstrike"
                + " +host_thread_mode 2 +mat_queue_mode 2 +cl_threaded_bone_setup 1"
                + " +fps_max " + p.getInt("fps", 60)
                + " +m_sensitivity " + sens
                + " -csarm_autojoin +sv_lan 1 +map " + map
                + " +bot_quota " + bots);
    }

    void launch(String args) {
        Log.i(TAG, "CSARM_LAUNCH args " + args);
        Intent in = new Intent(this, CSARMActivity.class);
        in.putExtra("args", args);
        startActivity(in);
    }
}
