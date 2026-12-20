package com.overpulse.launcher;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.TypedValue;
import android.view.Display;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.view.animation.DecelerateInterpolator;
import android.webkit.JavascriptInterface;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.URL;

/**
 * Full-screen offline WebView shell for the OverPulse OS Hub UI.
 *
 * Crash hardening for Android 16-18 Beta and AndVM:
 * - Activity startup, WebView creation, JS bridge registration and Ultron
 *   loopback probes are wrapped in try/catch.
 * - Any failure shows a visible native fallback screen with Retry and stock
 *   launcher options instead of crashing to a black screen.
 * - Edge-to-edge WindowInsets are applied without layout shift.
 * - The display mode requests the highest supported refresh rate up to 120 Hz.
 */
public class MainActivity extends Activity {
    private static final String OS_VERSION = "2.6";
    private static final int MAX_REFRESH_HZ = 120;
    private static final int COLOR_BG = 0xFF05070D;
    private static final int COLOR_INK = 0xFFF8FAFC;
    private static final int COLOR_ACCENT = 0xFF38BDF8;
    private static final int COLOR_MUTED = 0xFF94A3B8;

    private final Handler uiHandler = new Handler(Looper.getMainLooper());
    private FrameLayout rootView;
    private WebView webView;
    private View splashView;
    private boolean splashDismissed;
    private boolean fallbackShown;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        try {
            requestWindowFeature(Window.FEATURE_NO_TITLE);
            configureWindow();
            rootView = new FrameLayout(this);
            rootView.setBackgroundColor(COLOR_BG);
            setContentView(rootView);
            applyEdgeToEdge(rootView);
            configureHighRefresh();

            if (!initWebViewSafe()) {
                return;
            }

            splashView = buildSplash();
            splashView.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    dismissSplash();
                }
            });
            rootView.addView(splashView, new FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT));

            // Safety fallback: never hold boot on the splash for more than a moment.
            uiHandler.postDelayed(new Runnable() {
                @Override
                public void run() {
                    dismissSplash();
                }
            }, 1500);

            if (savedInstanceState != null) {
                try {
                    webView.restoreState(savedInstanceState);
                    if (webView.getUrl() == null) {
                        loadHubSafe();
                    }
                } catch (Throwable restoreError) {
                    loadHubSafe();
                }
            } else {
                loadHubSafe();
            }
        } catch (Throwable startupError) {
            showFallback("OverPulse Launcher could not finish startup.", startupError);
        }
    }

    private void configureWindow() {
        try {
            Window window = getWindow();
            window.addFlags(WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                window.setStatusBarColor(Color.TRANSPARENT);
                window.setNavigationBarColor(Color.TRANSPARENT);
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                window.setNavigationBarContrastEnforced(false);
                window.setStatusBarContrastEnforced(false);
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                window.setDecorFitsSystemWindows(false);
                WindowInsetsController controller = window.getInsetsController();
                if (controller != null) {
                    controller.setSystemBarsBehavior(
                            WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                }
            } else {
                View decor = window.getDecorView();
                decor.setSystemUiVisibility(
                        View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                                | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                                | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
            }
        } catch (Throwable ignored) {
            // Window styling is best effort. The launcher content still renders.
        }
    }

    private void applyEdgeToEdge(final View root) {
        try {
            root.setOnApplyWindowInsetsListener(new View.OnApplyWindowInsetsListener() {
                @Override
                public WindowInsets onApplyWindowInsets(View view, WindowInsets insets) {
                    try {
                        int left;
                        int top;
                        int right;
                        int bottom;
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Insets bars = insets.getInsets(
                                    WindowInsets.Type.systemBars()
                                            | WindowInsets.Type.displayCutout());
                            left = bars.left;
                            top = bars.top;
                            right = bars.right;
                            bottom = bars.bottom;
                        } else {
                            left = insets.getSystemWindowInsetLeft();
                            top = insets.getSystemWindowInsetTop();
                            right = insets.getSystemWindowInsetRight();
                            bottom = insets.getSystemWindowInsetBottom();
                        }
                        // Stable padding keeps WebView content clear of cutouts and bars
                        // and prevents layout shift when transient bars animate.
                        view.setPadding(left, top, right, bottom);
                    } catch (Throwable ignored) {
                        // Keep default insets handling.
                    }
                    return insets;
                }
            });
            root.requestApplyInsets();
        } catch (Throwable ignored) {
            // Edge-to-edge is best effort on unusual WebView/VM implementations.
        }
    }

    private void configureHighRefresh() {
        try {
            Display display = getDisplay();
            if (display == null) {
                display = getWindowManager().getDefaultDisplay();
            }
            if (display == null) {
                return;
            }
            Display.Mode bestMode = null;
            float bestRate = 0f;
            Display.Mode[] modes = display.getSupportedModes();
            if (modes != null) {
                for (Display.Mode mode : modes) {
                    if (mode == null) {
                        continue;
                    }
                    float rate = mode.getRefreshRate();
                    if (rate > 0f && rate <= MAX_REFRESH_HZ + 0.5f && rate > bestRate) {
                        bestRate = rate;
                        bestMode = mode;
                    }
                }
            }
            if (bestMode == null && display.getRefreshRate() > 0f) {
                bestRate = Math.min(display.getRefreshRate(), MAX_REFRESH_HZ);
            }
            WindowManager.LayoutParams params = getWindow().getAttributes();
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && bestMode != null) {
                params.preferredDisplayModeId = bestMode.getModeId();
            }
            if (bestRate > 0f) {
                params.preferredRefreshRate = bestRate;
            }
            getWindow().setAttributes(params);
        } catch (Throwable ignored) {
            // Refresh rate selection is optional. The system default stays active.
        }
    }

    private boolean initWebViewSafe() {
        try {
            webView = new WebView(this);
            webView.setBackgroundColor(COLOR_BG);
            webView.setOverScrollMode(View.OVER_SCROLL_NEVER);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.KITKAT) {
                WebView.setWebContentsDebuggingEnabled(false);
            }
            WebSettings settings = webView.getSettings();
            if (settings != null) {
                settings.setJavaScriptEnabled(true);
                settings.setDomStorageEnabled(true);
                settings.setAllowFileAccess(true);
                settings.setAllowContentAccess(true);
                settings.setLoadWithOverviewMode(true);
                settings.setUseWideViewPort(true);
                settings.setMediaPlaybackRequiresUserGesture(false);
                settings.setSupportZoom(false);
                settings.setBuiltInZoomControls(false);
            }
            try {
                webView.addJavascriptInterface(new OverPulseBridge(), "OverPulseNative");
            } catch (Throwable bridgeError) {
                // The Hub UI must still load if the JS bridge is unavailable.
            }
            webView.setWebViewClient(new WebViewClient() {
                @Override
                public void onPageFinished(WebView view, String url) {
                    super.onPageFinished(view, url);
                    uiHandler.postDelayed(new Runnable() {
                        @Override
                        public void run() {
                            dismissSplash();
                        }
                    }, 280);
                }

                @Override
                public void onReceivedError(WebView view, WebResourceRequest request,
                        WebResourceError error) {
                    super.onReceivedError(view, request, error);
                    try {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M
                                || request == null || request.isForMainFrame()) {
                            String detail = error != null ? String.valueOf(error.getDescription())
                                    : "asset load error";
                            showFallback("Hub UI could not load: " + detail, null);
                        }
                    } catch (Throwable ignored) {
                        showFallback("Hub UI could not load.", null);
                    }
                }

                @Override
                public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
                    showFallback("The WebView renderer stopped. Tap Retry to restart.", null);
                    return true;
                }
            });
            webView.setWebChromeClient(new WebChromeClient());
            rootView.addView(webView, new FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT));
            return true;
        } catch (Throwable webError) {
            if (webView != null) {
                try {
                    webView.destroy();
                } catch (Throwable ignored) {
                    // Ignore cleanup errors.
                }
                webView = null;
            }
            showFallback("WebView is missing or could not start. Install/enable Android System WebView, or use the stock launcher.", webError);
            return false;
        }
    }

    private View buildSplash() {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER);
        box.setBackgroundColor(COLOR_BG);
        box.setClickable(true);
        box.setFocusable(true);

        TextView title = new TextView(this);
        title.setText("OVERPULSE");
        title.setTextColor(COLOR_INK);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 44);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setLetterSpacing(0.14f);
        title.setGravity(Gravity.CENTER);
        box.addView(title);

        View accent = new View(this);
        accent.setBackgroundColor(COLOR_ACCENT);
        LinearLayout.LayoutParams accentLp = new LinearLayout.LayoutParams(dp(124), dp(3));
        accentLp.topMargin = dp(14);
        accentLp.bottomMargin = dp(14);
        box.addView(accent, accentLp);

        TextView subtitle = new TextView(this);
        subtitle.setText("GAMING OS v" + OS_VERSION);
        subtitle.setTextColor(COLOR_ACCENT);
        subtitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 16);
        subtitle.setTypeface(Typeface.DEFAULT_BOLD);
        subtitle.setLetterSpacing(0.28f);
        subtitle.setGravity(Gravity.CENTER);
        box.addView(subtitle);

        TextView hint = new TextView(this);
        hint.setText("ANDROID 18 BETA • HOLOGRAPHIC HUB");
        hint.setTextColor(COLOR_MUTED);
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
        try {
            splash.animate()
                    .alpha(0f)
                    .translationY(-dp(12))
                    .scaleX(0.98f)
                    .scaleY(0.98f)
                    .setDuration(320)
                    .setInterpolator(new DecelerateInterpolator(1.7f))
                    .withEndAction(new Runnable() {
                        @Override
                        public void run() {
                            if (splash.getParent() instanceof ViewGroup) {
                                ((ViewGroup) splash.getParent()).removeView(splash);
                            }
                        }
                    })
                    .start();
        } catch (Throwable ignored) {
            if (splash.getParent() instanceof ViewGroup) {
                ((ViewGroup) splash.getParent()).removeView(splash);
            }
        }
    }

    private void loadHubSafe() {
        try {
            if (webView == null) {
                showFallback("WebView is not ready.", null);
                return;
            }
            webView.loadUrl("file:///android_asset/index.html");
        } catch (Throwable loadError) {
            showFallback("Hub UI could not start.", loadError);
        }
    }

    private String shortError(Throwable error) {
        if (error == null) {
            return "";
        }
        String name = error.getClass().getSimpleName();
        String message = error.getMessage();
        if (message == null || message.trim().isEmpty()) {
            return name;
        }
        if (message.length() > 180) {
            message = message.substring(0, 180) + "...";
        }
        return name + ": " + message;
    }

    private void showFallback(String message, Throwable error) {
        try {
            if (rootView == null) {
                rootView = new FrameLayout(this);
                setContentView(rootView);
                applyEdgeToEdge(rootView);
            }
            fallbackShown = true;
            splashDismissed = true;
            splashView = null;
            if (webView != null) {
                final WebView oldWebView = webView;
                webView = null;
                try {
                    oldWebView.stopLoading();
                    oldWebView.destroy();
                } catch (Throwable ignored) {
                    // Ignore cleanup errors.
                }
            }
            rootView.removeAllViews();
            rootView.setBackgroundColor(COLOR_BG);

            LinearLayout panel = new LinearLayout(this);
            panel.setOrientation(LinearLayout.VERTICAL);
            panel.setGravity(Gravity.CENTER);
            panel.setBackgroundColor(COLOR_BG);
            panel.setPadding(dp(28), dp(28), dp(28), dp(28));
            panel.setClickable(true);

            TextView title = new TextView(this);
            title.setText("OVERPULSE OS v" + OS_VERSION);
            title.setTextColor(COLOR_INK);
            title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 30);
            title.setTypeface(Typeface.DEFAULT_BOLD);
            title.setGravity(Gravity.CENTER);
            panel.addView(title);

            TextView heading = new TextView(this);
            heading.setText("LAUNCHER FALLBACK SCREEN");
            heading.setTextColor(COLOR_ACCENT);
            heading.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
            heading.setLetterSpacing(0.16f);
            heading.setTypeface(Typeface.DEFAULT_BOLD);
            heading.setGravity(Gravity.CENTER);
            LinearLayout.LayoutParams headLp = new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT);
            headLp.topMargin = dp(12);
            panel.addView(heading, headLp);

            TextView body = new TextView(this);
            body.setText(message == null || message.isEmpty()
                    ? "OverPulse Launcher hit an unexpected error." : message);
            body.setTextColor(COLOR_INK);
            body.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
            body.setGravity(Gravity.CENTER);
            body.setLineSpacing(dp(2), 1f);
            LinearLayout.LayoutParams bodyLp = new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT);
            bodyLp.topMargin = dp(16);
            panel.addView(body, bodyLp);

            String detail = shortError(error);
            if (!detail.isEmpty()) {
                TextView detailView = new TextView(this);
                detailView.setText(detail);
                detailView.setTextColor(COLOR_MUTED);
                detailView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
                detailView.setGravity(Gravity.CENTER);
                LinearLayout.LayoutParams detailLp = new LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT);
                detailLp.topMargin = dp(10);
                panel.addView(detailView, detailLp);
            }

            TextView note = new TextView(this);
            note.setText("The stock Android launcher stays installed as a fallback. "
                    + "OverPulse did not exit to a black screen.");
            note.setTextColor(COLOR_MUTED);
            note.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
            note.setGravity(Gravity.CENTER);
            LinearLayout.LayoutParams noteLp = new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT);
            noteLp.topMargin = dp(14);
            panel.addView(note, noteLp);

            Button retry = new Button(this);
            retry.setText("Retry OverPulse Launcher");
            retry.setAllCaps(false);
            retry.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    try {
                        recreate();
                    } catch (Throwable ignored) {
                        showFallback("Retry failed. Choose the stock launcher in Android settings.", null);
                    }
                }
            });
            LinearLayout.LayoutParams retryLp = new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT);
            retryLp.topMargin = dp(22);
            panel.addView(retry, retryLp);

            Button homeSettings = new Button(this);
            homeSettings.setText("Open Home App Settings");
            homeSettings.setAllCaps(false);
            homeSettings.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    try {
                        Intent intent = new Intent(Settings.ACTION_HOME_SETTINGS);
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                        startActivity(intent);
                    } catch (Throwable openError) {
                        try {
                            Intent fallback = new Intent(Settings.ACTION_SETTINGS);
                            fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                            startActivity(fallback);
                        } catch (Throwable ignored) {
                            try {
                                Toast.makeText(MainActivity.this,
                                        "Open Settings > Apps > Default apps > Home app",
                                        Toast.LENGTH_LONG).show();
                            } catch (Throwable ignoredToast) {
                                // Last-resort feedback already visible in this screen.
                            }
                        }
                    }
                }
            });
            LinearLayout.LayoutParams settingsLp = new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT);
            settingsLp.topMargin = dp(10);
            panel.addView(homeSettings, settingsLp);

            rootView.addView(panel, new FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.MATCH_PARENT));
        } catch (Throwable fatal) {
            try {
                TextView minimal = new TextView(this);
                minimal.setText("OVERPULSE OS v" + OS_VERSION
                        + "\nLauncher fallback active.\nUse the stock launcher in Android Settings > Home app.");
                minimal.setTextColor(COLOR_INK);
                minimal.setBackgroundColor(COLOR_BG);
                minimal.setGravity(Gravity.CENTER);
                minimal.setPadding(dp(24), dp(24), dp(24), dp(24));
                setContentView(minimal);
            } catch (Throwable ignored) {
                // The Activity framework will show its own error if even a TextView fails.
            }
        }
    }

    private String probeUltron() {
        for (int port : new int[] {8080, 8081}) {
            HttpURLConnection connection = null;
            try {
                URL url = new URL("http://127.0.0.1:" + port + "/health");
                connection = (HttpURLConnection) url.openConnection(Proxy.NO_PROXY);
                connection.setConnectTimeout(650);
                connection.setReadTimeout(650);
                connection.setRequestMethod("GET");
                connection.setUseCaches(false);
                int code = connection.getResponseCode();
                if (code >= 200 && code < 400) {
                    return "127.0.0.1:" + port;
                }
            } catch (Throwable ignored) {
                // 8080 down: try the 8081 loopback fallback.
            } finally {
                if (connection != null) {
                    try {
                        connection.disconnect();
                    } catch (Throwable ignored) {
                        // Ignore disconnect errors.
                    }
                }
            }
        }
        return null;
    }

    /** Safe JS bridge. Every native call catches errors and stays on loopback. */
    public final class OverPulseBridge {
        @JavascriptInterface
        public String getVersion() {
            return OS_VERSION;
        }

        @JavascriptInterface
        public String getPlatform() {
            return "android-" + Build.VERSION.SDK_INT;
        }

        @JavascriptInterface
        public boolean isUltronReachable() {
            try {
                return probeUltron() != null;
            } catch (Throwable ignored) {
                return false;
            }
        }

        @JavascriptInterface
        public String getUltronEndpoint() {
            try {
                String endpoint = probeUltron();
                return endpoint == null ? "" : endpoint;
            } catch (Throwable ignored) {
                return "";
            }
        }

        @JavascriptInterface
        public void openHomeSettings() {
            try {
                Intent intent = new Intent(Settings.ACTION_HOME_SETTINGS);
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                startActivity(intent);
            } catch (Throwable ignored) {
                // Fallback screen remains visible.
            }
        }
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus && !fallbackShown) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    WindowInsetsController controller = getWindow().getInsetsController();
                    if (controller != null) {
                        controller.setSystemBarsBehavior(
                                WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                    }
                }
            } catch (Throwable ignored) {
                // Keep the current system bar state.
            }
        }
    }

    @Override
    public void onBackPressed() {
        try {
            if (webView != null && webView.canGoBack()) {
                webView.goBack();
                return;
            }
        } catch (Throwable ignored) {
            // Fall through to moving the HOME task to the background.
        }
        try {
            moveTaskToBack(true);
        } catch (Throwable ignored) {
            super.onBackPressed();
        }
    }

    @Override
    protected void onSaveInstanceState(Bundle outState) {
        super.onSaveInstanceState(outState);
        try {
            if (webView != null && outState != null) {
                webView.saveState(outState);
            }
        } catch (Throwable ignored) {
            // State save is best effort; startup still recovers cleanly.
        }
    }

    @Override
    protected void onDestroy() {
        uiHandler.removeCallbacksAndMessages(null);
        splashView = null;
        if (webView != null) {
            try {
                webView.destroy();
            } catch (Throwable ignored) {
                // Ignore WebView teardown errors.
            }
            webView = null;
        }
        super.onDestroy();
    }
}
