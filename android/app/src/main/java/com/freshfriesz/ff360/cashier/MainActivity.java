package com.freshfriesz.ff360.cashier;

import android.Manifest;
import android.app.Activity;
import android.bluetooth.BluetoothManager;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import androidx.webkit.JavaScriptReplyProxy;
import androidx.webkit.WebMessageCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Thin cashier shell: one WebView showing the existing FF360 web app, plus a receipt printer
 * bridge that only the app's own origin can reach. No other native capability is exposed.
 */
public class MainActivity extends Activity {
    static final String ORIGIN = "https://freshfriesz.com";
    static final String BRIDGE = "FF360NativePrinter";
    private static final int REQUEST_BLUETOOTH = 360;

    private final ExecutorService printThread = Executors.newSingleThreadExecutor();
    private final AtomicBoolean busy = new AtomicBoolean(false);
    private final Handler main = new Handler(Looper.getMainLooper());
    private WebView web;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG);
        web = new WebView(this);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        s.setSupportMultipleWindows(false);
        s.setJavaScriptCanOpenWindowsAutomatically(false);
        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return !isAppUrl(request.getUrl()) && openOutside(request.getUrl());
            }
        });
        // Without a chrome client Android cancels every alert() and confirm() silently, so each
        // confirmation in the web app would read as "no". The default client shows the standard
        // dialogs and still denies camera, microphone, location, file and new-window requests.
        web.setWebChromeClient(new WebChromeClient());
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            // The object is injected only into main-frame documents of exactly this origin.
            WebViewCompat.addWebMessageListener(web, BRIDGE, Collections.singleton(ORIGIN), this::onBridgeMessage);
        }
        setContentView(web);
        if (state == null) web.loadUrl(ORIGIN + "/");
        else web.restoreState(state);
    }

    static boolean isAppUrl(Uri u) {
        return u != null && "https".equals(u.getScheme()) && "freshfriesz.com".equals(u.getHost()) && u.getPort() == -1 && u.getUserInfo() == null;
    }

    private boolean openOutside(Uri u) {
        if (u == null || !"https".equals(u.getScheme())) return true; // drop non-https navigations
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, u).addCategory(Intent.CATEGORY_BROWSABLE));
        } catch (ActivityNotFoundException ignored) {
            // No browser: stay on the current page.
        }
        return true;
    }

    private void onBridgeMessage(WebView view, WebMessageCompat message, Uri sourceOrigin, boolean isMainFrame, JavaScriptReplyProxy reply) {
        String data = message.getType() == WebMessageCompat.TYPE_STRING ? message.getData() : null;
        String id = BridgeRequest.idOf(data);
        if (!isMainFrame || sourceOrigin == null || !ORIGIN.equals(sourceOrigin.toString().replaceAll("/$", ""))) {
            send(reply, error(id, "bad_origin"));
            return;
        }
        BridgeRequest req;
        try {
            req = BridgeRequest.parse(data);
        } catch (IllegalArgumentException e) {
            send(reply, error(id, e.getMessage()));
            return;
        }
        if (!bluetoothAllowed()) {
            send(reply, error(req.id, "permission_required"));
            return;
        }
        BluetoothManager bm = getSystemService(BluetoothManager.class);
        if ("list".equals(req.op)) {
            try {
                List<BluetoothPrinter.Printer> printers = BluetoothPrinter.paired(bm == null ? null : bm.getAdapter());
                JSONArray arr = new JSONArray();
                for (BluetoothPrinter.Printer p : printers) arr.put(new JSONObject().put("name", p.name).put("address", p.address));
                send(reply, ok(req.id).put("printers", arr));
            } catch (BluetoothPrinter.PrintError e) {
                send(reply, error(req.id, e.code));
            } catch (JSONException e) {
                send(reply, error(req.id, "internal"));
            }
            return;
        }
        if (!busy.compareAndSet(false, true)) {
            send(reply, error(req.id, "busy"));
            return;
        }
        printThread.execute(() -> {
            JSONObject result;
            try {
                int n = BluetoothPrinter.print(bm == null ? null : bm.getAdapter(), req.address, req.job);
                result = ok(req.id).put("printed", n);
            } catch (BluetoothPrinter.PrintError e) {
                result = error(req.id, e.code);
            } catch (JSONException | RuntimeException e) {
                result = error(req.id, "internal");
            } finally {
                busy.set(false);
            }
            JSONObject done = result;
            main.post(() -> send(reply, done));
        });
    }

    private boolean bluetoothAllowed() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true;
        if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED) return true;
        requestPermissions(new String[] {Manifest.permission.BLUETOOTH_CONNECT}, REQUEST_BLUETOOTH);
        return false;
    }

    private static JSONObject ok(String id) {
        try {
            return new JSONObject().put("v", 1).put("id", id).put("ok", true);
        } catch (JSONException e) {
            throw new IllegalStateException(e);
        }
    }

    private static JSONObject error(String id, String code) {
        try {
            return new JSONObject().put("v", 1).put("id", id == null ? JSONObject.NULL : id).put("ok", false).put("error", code);
        } catch (JSONException e) {
            throw new IllegalStateException(e);
        }
    }

    private static void send(JavaScriptReplyProxy reply, JSONObject body) {
        // Replies exist only for listeners registered after the same feature check.
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) reply.postMessage(body.toString());
    }

    @Override
    protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        web.saveState(out);
    }

    @Override
    public void onBackPressed() {
        if (web.canGoBack()) web.goBack();
        else super.onBackPressed();
    }

    @Override
    protected void onDestroy() {
        printThread.shutdownNow();
        web.destroy();
        super.onDestroy();
    }
}
