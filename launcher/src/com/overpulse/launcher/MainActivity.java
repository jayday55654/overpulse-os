package com.overpulse.launcher;

import android.app.Activity;
import android.graphics.Typeface;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowManager;
import android.view.animation.DecelerateInterpolator;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;

/**
 * Full-screen offline WebView shell for the Overpulse OS Hub UI.
 *
 * The Hub UI is bundled in the APK as assets/index.html and starts in demo
 * mode when the local Python server is not running. A short OVERPULSE
 * splash overlay shows on launch and fades out as soon as the Hub is ready.
 */
public class MainActivity extends Activity {
    private static final String REMOTE_TAILWIND =
            "https://www.gstatic.com/antigravity/web/dev/tailwindcss.min.js";
    private static final String LOCAL_TAILWIND = "offline-tailwind.js";

    private final Handler uiHandler = new Handler(Looper.getMainLooper());
    private WebView webView;
    private View splashView;
    private boolean splashDismissed;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        requestWindowFeature(Window.FEATURE_NO_TITLE);
        getWindow().setFlags(
                WindowManager.LayoutParams.FLAG_FULLSCREEN,
                WindowManager.LayoutParams.FLAG_FULLSCREEN);

        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(0xFF05070D);

        webView = new WebView(this);
        webView.setBackgroundColor(0xFF05070D);
        webView.setOverScrollMode(View.OVER_SCROLL_NEVER);

        WebSettings settings = webView.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(true);
        settings.setAllowContentAccess(true);
        settings.setLoadWithOverviewMode(true);
        settings.setUseWideViewPort(true);
        settings.setMediaPlaybackRequiresUserGesture(false);

        webView.setWebViewClient(new WebViewClient() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                if (request != null && request.getUrl() != null) {
                    String url = request.getUrl().toString();
                    if (url.startsWith(REMOTE_TAILWIND)) {
                        try {
                            InputStream in = getAssets().open(LOCAL_TAILWIND);
                            return new WebResourceResponse("application/javascript", "UTF-8", in);
                        } catch (IOException ignored) {
                            // Fall back to the normal request if the asset is missing.
                        }
                    }
                }
                return super.shouldInterceptRequest(view, request);
            }

            @Override
            public void onPageFinished(WebView view, String url) {
                super.onPageFinished(view, url);
                // Let the first Hub frame draw, then fade out fast.
                uiHandler.postDelayed(new Runnable() {
                    @Override
                    public void run() {
                        dismissSplash();
                    }
                }, 350);
            }
        });
        webView.setWebChromeClient(new WebChromeClient());
        root.addView(webView, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT));

        splashView = buildSplash();
        splashView.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                dismissSplash();
            }
        });
        root.addView(splashView, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT));
        setContentView(root);

        // Safety fallback: never hold boot for more than a moment.
        uiHandler.postDelayed(new Runnable() {
            @Override
            public void run() {
                dismissSplash();
            }
        }, 1500);

        if (savedInstanceState != null) {
            webView.restoreState(savedInstanceState);
        } else {
            loadHub();
        }
        hideSystemUi();
    }

    private View buildSplash() {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER);
        box.setBackgroundColor(0xFF05070D);
        box.setClickable(true);
        box.setFocusable(true);

        TextView title = new TextView(this);
        title.setText("OVERPULSE");
        title.setTextColor(0xFFF8FAFC);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 44);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setLetterSpacing(0.14f);
        title.setGravity(Gravity.CENTER);
        box.addView(title);

        View accent = new View(this);
        accent.setBackgroundColor(0xFF38BDF8);
        LinearLayout.LayoutParams accentLp = new LinearLayout.LayoutParams(dp(124), dp(3));
        accentLp.topMargin = dp(14);
        accentLp.bottomMargin = dp(14);
        box.addView(accent, accentLp);

        TextView subtitle = new TextView(this);
        subtitle.setText("GAMING OS v2.5");
        subtitle.setTextColor(0xFF38BDF8);
        subtitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        subtitle.setTypeface(Typeface.DEFAULT_BOLD);
        subtitle.setLetterSpacing(0.28f);
        subtitle.setGravity(Gravity.CENTER);
        box.addView(subtitle);

        TextView hint = new TextView(this);
        hint.setText("ANDROID 18 HOLOGRAPHIC HUB");
        hint.setTextColor(0xFF94A3B8);
        hint.setTextSize(TypedValue.COMPLEX_UNIT_SP, 10);
        hint.setLetterSpacing(0.2f);
        hint.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams hintLp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT);
        hintLp.topMargin = dp(18);
        box.addView(hint, hintLp);

        return box;
    }

    private int dp(int value) {
        return (int) (value * getResources().getDisplayMetrics().density + 0.5f);
    }

    private void dismissSplash() {
        if (splashDismissed || splashView == null) {
            return;
        }
        splashDismissed = true;
        final View splash = splashView;
        splashView = null;
        splash.animate()
                .alpha(0f)
                .setDuration(260)
                .setInterpolator(new DecelerateInterpolator())
                .withEndAction(new Runnable() {
                    @Override
                    public void run() {
                        if (splash.getParent() instanceof ViewGroup) {
                            ((ViewGroup) splash.getParent()).removeView(splash);
                        }
                    }
                })
                .start();
    }

    private void loadHub() {
        try {
            InputStream in = getAssets().open("index.html");
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buffer = new byte[8192];
            int count;
            while ((count = in.read(buffer)) != -1) {
                out.write(buffer, 0, count);
            }
            in.close();
            String html = new String(out.toByteArray(), "UTF-8");
            // Serve the bundled stylesheet locally: zero external CDN calls.
            html = html.replace(REMOTE_TAILWIND, LOCAL_TAILWIND);
            webView.loadDataWithBaseURL(
                    "file:///android_asset/", html, "text/html", "UTF-8", null);
        } catch (IOException e) {
            webView.loadUrl("file:///android_asset/index.html");
        }
    }

    private void hideSystemUi() {
        View decor = getWindow().getDecorView();
        decor.setSystemUiVisibility(
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                        | View.SYSTEM_UI_FLAG_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                        | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                        | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) {
            hideSystemUi();
        }
    }

    @Override
    public void onBackPressed() {
        if (webView != null && webView.canGoBack()) {
            webView.goBack();
        } else {
            super.onBackPressed();
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle outState) {
        super.onSaveInstanceState(outState);
        if (webView != null) {
            webView.saveState(outState);
        }
    }

    @Override
    protected void onDestroy() {
        uiHandler.removeCallbacksAndMessages(null);
        splashView = null;
        if (webView != null) {
            webView.destroy();
            webView = null;
        }
        super.onDestroy();
    }
}
