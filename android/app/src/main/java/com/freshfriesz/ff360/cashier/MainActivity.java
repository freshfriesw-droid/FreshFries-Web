package com.freshfriesz.ff360.cashier;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.bluetooth.BluetoothManager;
import android.content.ActivityNotFoundException;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.ViewGroup;
import android.webkit.RenderProcessGoneDetail;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;
import androidx.webkit.JavaScriptReplyProxy;
import androidx.webkit.WebMessageCompat;
import androidx.webkit.WebViewCompat;
import androidx.webkit.WebViewFeature;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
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
 * bridge and a report saver that only the app's own origin can reach. Files are saved and picked in
 * Android's own screens, so the app needs no storage permission.
 */
public class MainActivity extends Activity {
    static final String ORIGIN = "https://freshfriesz.com";
    static final String BRIDGE = "FF360NativePrinter";
    static final String FILES = "FF360NativeFiles";
    private static final int REQUEST_BLUETOOTH = 360;
    private static final int REQUEST_SAVE = 361;
    private static final int REQUEST_PICK = 362;
    private static final long PAGE_LOST_AGAIN_MS = 60_000;

    private final ExecutorService printThread = Executors.newSingleThreadExecutor();
    private final ExecutorService fileThread = Executors.newSingleThreadExecutor();
    private final AtomicBoolean busy = new AtomicBoolean(false);
    private final Handler main = new Handler(Looper.getMainLooper());
    private WebView web;
    private PageFile saving;
    private ValueCallback<Uri[]> picking;
    private AlertDialog asking;
    private long pageLostAt = -PAGE_LOST_AGAIN_MS;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        WebView.setWebContentsDebuggingEnabled(BuildConfig.DEBUG);
        web = newPage();
        if (state == null || web.restoreState(state) == null) web.loadUrl(ORIGIN + "/");
    }

    private WebView newPage() {
        WebView web = new WebView(this);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        s.setSupportMultipleWindows(false);
        s.setJavaScriptCanOpenWindowsAutomatically(false);
        // The new-order ring starts by itself; the default would keep it silent until someone touches the page.
        s.setMediaPlaybackRequiresUserGesture(false);
        // The page rings only while it is visible, so the screen stays on while the app is open in front.
        web.setKeepScreenOn(true);
        web.setWebViewClient(new WebViewClient() {
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return !isAppUrl(request.getUrl()) && openOutside(request.getUrl());
            }

            @Override
            public void onReceivedError(WebView view, WebResourceRequest request, WebResourceError error) {
                // Only before the web app's own offline page is kept on the device; later that page answers.
                if (request.isForMainFrame()) askToOpenAgain(R.string.page_unreachable);
            }

            @Override
            public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) {
                return pageLost(view);
            }
        });
        // Without a chrome client Android cancels every alert() and confirm() silently, so each
        // confirmation in the web app would read as "no". The default client shows the standard
        // dialogs and still denies camera, microphone, location and new-window requests.
        web.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView view, ValueCallback<Uri[]> callback, FileChooserParams params) {
                return pickFile(callback, params.getAcceptTypes());
            }
        });
        if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            // The object is injected only into main-frame documents of exactly this origin.
            WebViewCompat.addWebMessageListener(web, BRIDGE, Collections.singleton(ORIGIN), this::onBridgeMessage);
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
                WebViewCompat.addWebMessageListener(web, FILES, Collections.singleton(ORIGIN), this::onFileMessage);
                WebViewCompat.addDocumentStartJavaScript(web, pageFilesScript(), Collections.singleton(ORIGIN));
            }
        }
        setContentView(web);
        return web;
    }

    /**
     * Android stopped the page's process, usually for lack of memory. Unhandled, that closes the whole app, with a
     * print or a file save in the middle. The page opens again by itself once; if it is lost again soon, the user decides.
     */
    private boolean pageLost(WebView lost) {
        if (lost != web) return true;
        ((ViewGroup) lost.getParent()).removeView(lost);
        lost.destroy();
        picking = null; // its answer belonged to the lost page
        web = newPage();
        long now = SystemClock.elapsedRealtime();
        boolean again = now - pageLostAt < PAGE_LOST_AGAIN_MS;
        pageLostAt = now;
        if (again) {
            askToOpenAgain(R.string.page_lost_again);
        } else {
            say(R.string.page_lost);
            web.loadUrl(ORIGIN + "/");
        }
        return true;
    }

    private void askToOpenAgain(int text) {
        if (isFinishing() || isDestroyed() || (asking != null && asking.isShowing())) return;
        asking = new AlertDialog.Builder(this).setMessage(text).setCancelable(false)
            .setPositiveButton(R.string.open_again, (d, b) -> web.loadUrl(ORIGIN + "/")).show();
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

    private static boolean fromApp(Uri sourceOrigin, boolean isMainFrame) {
        return isMainFrame && sourceOrigin != null && ORIGIN.equals(sourceOrigin.toString().replaceAll("/$", ""));
    }

    private String pageFilesScript() {
        try (InputStream in = getResources().openRawResource(R.raw.page_files)) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] part = new byte[4096];
            for (int n; (n = in.read(part)) > 0; ) out.write(part, 0, n);
            return new String(out.toByteArray(), StandardCharsets.UTF_8);
        } catch (IOException e) {
            throw new IllegalStateException(e);
        }
    }

    private void say(int text) {
        Toast.makeText(this, text, Toast.LENGTH_LONG).show();
    }

    /** A finished report from the page: Android's save screen opens and the user chooses the place. */
    private void onFileMessage(WebView view, WebMessageCompat message, Uri sourceOrigin, boolean isMainFrame, JavaScriptReplyProxy reply) {
        if (!fromApp(sourceOrigin, isMainFrame)) return;
        if (saving != null) {
            say(R.string.save_busy);
            return;
        }
        try {
            PageFile file = PageFile.parse(message.getType() == WebMessageCompat.TYPE_STRING ? message.getData() : null);
            saving = file;
            startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType(file.type).putExtra(Intent.EXTRA_TITLE, file.name), REQUEST_SAVE);
        } catch (IllegalArgumentException | ActivityNotFoundException e) {
            saving = null;
            say(R.string.save_failed);
        }
    }

    private boolean pickFile(ValueCallback<Uri[]> callback, String[] accept) {
        if (picking != null) picking.onReceiveValue(null);
        picking = callback;
        List<String> types = new ArrayList<>();
        for (String t : accept) if (t.indexOf('/') > 0) types.add(t);
        Intent pick = new Intent(Intent.ACTION_GET_CONTENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*");
        if (!types.isEmpty()) pick.putExtra(Intent.EXTRA_MIME_TYPES, types.toArray(new String[0]));
        try {
            startActivityForResult(pick, REQUEST_PICK);
            return true;
        } catch (ActivityNotFoundException e) {
            picking = null;
            say(R.string.pick_failed);
            return false;
        }
    }

    @Override
    protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        Uri uri = result == RESULT_OK && data != null ? data.getData() : null;
        // Only Android's shared files: a plain path from another app could name this app's own private files.
        if (uri != null && !"content".equals(uri.getScheme())) uri = null;
        Uri chosen = uri;
        if (request == REQUEST_PICK && picking != null) {
            picking.onReceiveValue(uri == null ? null : new Uri[] {uri});
            picking = null;
        }
        if (request != REQUEST_SAVE) return;
        PageFile file = saving;
        saving = null;
        if (uri == null) return; // the user closed the save screen
        if (file == null) {
            say(R.string.save_failed); // Android restarted the app while the save screen was open
            return;
        }
        fileThread.execute(() -> {
            boolean saved;
            try (OutputStream out = getContentResolver().openOutputStream(chosen, "wt")) {
                saved = out != null;
                if (saved) out.write(file.data);
            } catch (IOException | RuntimeException e) {
                saved = false;
            }
            int text = saved ? R.string.save_done : R.string.save_failed;
            main.post(() -> say(text));
        });
    }

    private void onBridgeMessage(WebView view, WebMessageCompat message, Uri sourceOrigin, boolean isMainFrame, JavaScriptReplyProxy reply) {
        String data = message.getType() == WebMessageCompat.TYPE_STRING ? message.getData() : null;
        String id = BridgeRequest.idOf(data);
        if (!fromApp(sourceOrigin, isMainFrame)) {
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
        else moveTaskToBack(true); // the page stays open: Back must not throw away an unfinished sale
    }

    @Override
    protected void onDestroy() {
        printThread.shutdownNow();
        fileThread.shutdown(); // a report already being written is finished
        if (asking != null) asking.dismiss();
        web.destroy();
        super.onDestroy();
    }
}
