package app.finplay.tv;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.pm.ApplicationInfo;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.os.Bundle;
import android.util.SparseArray;
import android.view.KeyEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;

import java.io.IOException;
import java.io.InputStream;
import java.util.HashMap;
import java.util.Map;

/**
 * Finplay on Fire TV: the TV build of the web app (the same bundle as the Samsung
 * package) in a full-screen WebView. The remote's D-pad and select arrive as arrow
 * keys and Enter on their own; Back and the media keys are passed in under the key
 * names the app already uses for Samsung remotes (see src/tv.ts).
 */
public class MainActivity extends Activity {
    /** The bundle is served from here, an https address, so the page is a secure context. */
    private static final String ORIGIN = "https://appassets.finplay.local";

    private static final SparseArray<String> KEYS = new SparseArray<>();

    static {
        KEYS.put(KeyEvent.KEYCODE_BACK, "GoBack");
        KEYS.put(KeyEvent.KEYCODE_ESCAPE, "GoBack");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, "MediaPlayPause");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_PLAY, "MediaPlay");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_PAUSE, "MediaPause");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_STOP, "MediaStop");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_FAST_FORWARD, "MediaFastForward");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_REWIND, "MediaRewind");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_NEXT, "MediaTrackNext");
        KEYS.put(KeyEvent.KEYCODE_MEDIA_PREVIOUS, "MediaTrackPrevious");
        KEYS.put(KeyEvent.KEYCODE_CHANNEL_UP, "ChannelUp");
        KEYS.put(KeyEvent.KEYCODE_CHANNEL_DOWN, "ChannelDown");
        KEYS.put(KeyEvent.KEYCODE_PAGE_UP, "ChannelUp");
        KEYS.put(KeyEvent.KEYCODE_PAGE_DOWN, "ChannelDown");
    }

    private WebView web;
    private FrameLayout root;
    private View fullscreen;
    private Updater updater;

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        // Nobody touches the remote during a film.
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

        if ((getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0) WebView.setWebContentsDebuggingEnabled(true);

        root = new FrameLayout(this);
        root.setBackgroundColor(Color.BLACK);
        web = new WebView(this);
        web.setBackgroundColor(Color.BLACK);
        web.setFocusable(true);
        web.setFocusableInTouchMode(true);
        root.addView(web, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        setContentView(root);

        WebSettings settings = web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setDatabaseEnabled(true);
        // Players and trailers start on their own, as they do on Samsung.
        settings.setMediaPlaybackRequiresUserGesture(false);
        // The Jellyfin server is usually plain http on the home network.
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_ALWAYS_ALLOW);
        settings.setAllowFileAccess(false);
        settings.setLoadWithOverviewMode(true);
        settings.setUseWideViewPort(true);
        settings.setUserAgentString(settings.getUserAgentString() + " FinplayFireTV/" + BuildConfig.VERSION_NAME);

        web.addJavascriptInterface(new Bridge(), "FinplayAndroid");
        web.setWebViewClient(new Client());
        web.setWebChromeClient(new Chrome());

        updater = new Updater(this);
        if (state != null) web.restoreState(state);
        else web.loadUrl(BuildConfig.START_URL.isEmpty() ? ORIGIN + "/index.html" : BuildConfig.START_URL);
        web.requestFocus();
        if (BuildConfig.START_URL.isEmpty()) updater.check(false);
    }

    @Override
    public boolean dispatchKeyEvent(KeyEvent event) {
        String key = KEYS.get(event.getKeyCode());
        if (key == null) return super.dispatchKeyEvent(event);
        // Taken whole (down and up) so Android doesn't also act on it, as Back would by closing the app.
        if (event.getAction() == KeyEvent.ACTION_DOWN) {
            if (fullscreen != null && "GoBack".equals(key)) {
                web.getWebChromeClient().onHideCustomView();
                return true;
            }
            sendKey(key, event.getRepeatCount() > 0);
        }
        return true;
    }

    private void sendKey(String key, boolean repeat) {
        web.evaluateJavascript(
                "(function(k,r){var t=document.activeElement||document.body;"
                        + "t.dispatchEvent(new KeyboardEvent('keydown',{key:k,repeat:r,bubbles:true,cancelable:true}));"
                        + "})('" + key + "'," + repeat + ")",
                null);
    }

    @Override
    protected void onPause() {
        super.onPause();
        // Home on the remote: stop playing rather than carry on unseen.
        web.evaluateJavascript("document.querySelectorAll('video').forEach(function(v){v.pause()})", null);
        web.onPause();
    }

    @Override
    protected void onResume() {
        super.onResume();
        web.onResume();
    }

    @Override
    protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        web.saveState(state);
    }

    @Override
    protected void onDestroy() {
        updater.close();
        root.removeView(web);
        web.destroy();
        super.onDestroy();
    }

    /** What the page can ask of the app, as window.FinplayAndroid. */
    private class Bridge {
        @JavascriptInterface
        public void exit() {
            runOnUiThread(MainActivity.this::finish);
        }

        @JavascriptInterface
        public String version() {
            return BuildConfig.VERSION_NAME;
        }

        @JavascriptInterface
        public void checkForUpdate() {
            runOnUiThread(() -> updater.check(true));
        }
    }

    /** Serves the bundled app from assets/www at ORIGIN; everything else goes to the network. */
    private class Client extends WebViewClient {
        @Override
        public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
            String url = request.getUrl().toString();
            if (!url.startsWith(ORIGIN + "/")) return null;
            String path = request.getUrl().getPath();
            if (path == null || path.equals("/") || path.isEmpty()) path = "/index.html";
            try {
                InputStream data = getAssets().open("www" + path);
                Map<String, String> headers = new HashMap<>();
                headers.put("Cache-Control", "no-cache");
                headers.put("Access-Control-Allow-Origin", "*");
                return new WebResourceResponse(mime(path), mime(path).startsWith("text/") || path.endsWith(".js") ? "utf-8" : null, 200, "OK", headers, data);
            } catch (IOException missing) {
                return new WebResourceResponse("text/plain", "utf-8", 404, "Not Found", new HashMap<>(), null);
            }
        }

        @Override
        public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
            // Links stay inside the app; there is no other browser to send them to on a TV.
            return false;
        }
    }

    /** Video goes full screen in place, and no grey placeholder shows before it plays. */
    private class Chrome extends WebChromeClient {
        private CustomViewCallback callback;

        @Override
        public Bitmap getDefaultVideoPoster() {
            return Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888);
        }

        @Override
        public void onShowCustomView(View view, CustomViewCallback callback) {
            if (fullscreen != null) {
                callback.onCustomViewHidden();
                return;
            }
            fullscreen = view;
            this.callback = callback;
            root.addView(view, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }

        @Override
        public void onHideCustomView() {
            if (fullscreen == null) return;
            root.removeView(fullscreen);
            fullscreen = null;
            if (callback != null) callback.onCustomViewHidden();
            callback = null;
            web.requestFocus();
        }
    }

    private static String mime(String path) {
        String lower = path.toLowerCase();
        if (lower.endsWith(".html")) return "text/html";
        if (lower.endsWith(".js") || lower.endsWith(".mjs")) return "application/javascript";
        if (lower.endsWith(".css")) return "text/css";
        if (lower.endsWith(".json") || lower.endsWith(".map")) return "application/json";
        if (lower.endsWith(".svg")) return "image/svg+xml";
        if (lower.endsWith(".png")) return "image/png";
        if (lower.endsWith(".jpg") || lower.endsWith(".jpeg")) return "image/jpeg";
        if (lower.endsWith(".webp")) return "image/webp";
        if (lower.endsWith(".ico")) return "image/x-icon";
        if (lower.endsWith(".woff2")) return "font/woff2";
        if (lower.endsWith(".woff")) return "font/woff";
        if (lower.endsWith(".wasm")) return "application/wasm";
        return "application/octet-stream";
    }
}
