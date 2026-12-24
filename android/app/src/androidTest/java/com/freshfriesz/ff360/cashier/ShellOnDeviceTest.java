package com.freshfriesz.ff360.cashier;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;
import static org.junit.Assume.assumeTrue;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.provider.MediaStore;
import android.view.ViewGroup;
import android.webkit.WebView;
import androidx.test.core.app.ActivityScenario;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.runner.AndroidJUnit4;
import androidx.test.uiautomator.By;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;
import androidx.test.uiautomator.Until;
import java.io.File;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;

/**
 * The installed app on a real Android system (emulator in CI) against the published development site.
 * No account, order or printer is used: the sign-in attempt is made with a user that does not exist.
 */
@RunWith(AndroidJUnit4.class)
public class ShellOnDeviceTest {
    private static final long WAIT_MS = 90_000;
    private ActivityScenario<MainActivity> scenario;
    private UiDevice device;

    @Before
    public void open() throws Exception {
        device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation());
        scenario = ActivityScenario.launch(MainActivity.class);
        until("location.origin==='https://freshfriesz.com'&&document.readyState==='complete'&&!document.body.classList.contains('ff-booting')&&!!document.getElementById('loginBtn')&&!!client");
    }

    @After
    public void close() {
        if (scenario != null) scenario.close();
    }

    /** Evaluates a JavaScript expression in the page and returns its JSON text. */
    private String js(String expression) throws Exception {
        CountDownLatch done = new CountDownLatch(1);
        AtomicReference<String> out = new AtomicReference<>();
        scenario.onActivity(a -> {
            WebView web = (WebView) ((ViewGroup) a.findViewById(android.R.id.content)).getChildAt(0);
            web.evaluateJavascript("(()=>{try{return (" + expression + ")}catch(e){return 'error: '+e.message}})()", v -> {
                out.set(v);
                done.countDown();
            });
        });
        assertTrue("page did not answer: " + expression, done.await(20, TimeUnit.SECONDS));
        return out.get();
    }

    private void until(String condition) throws Exception {
        long end = System.currentTimeMillis() + WAIT_MS;
        String last = "";
        while (System.currentTimeMillis() < end) {
            last = js(condition);
            if ("true".equals(last)) return;
            Thread.sleep(500);
        }
        throw new AssertionError("not reached: " + condition + " (last " + last + ", status " + js("document.getElementById('loginStatus')?.textContent||document.title") + ")");
    }

    @Test
    public void bridgeIsInjectedIntoTheAppPage() throws Exception {
        assertEquals("true", js("typeof FF360NativePrinter==='object'&&typeof FF360NativePrinter.postMessage==='function'"));
    }

    @Test
    public void passwordSignInReachesTheServerInsideTheApp() throws Exception {
        js("(document.getElementById('email').value='qa.emulator.no.such.user',document.getElementById('password').value='not-a-password',document.getElementById('loginBtn').click(),true)");
        // index.html shows this text only for the server's own invalid_credentials answer, never for a network or script failure.
        until("document.getElementById('loginStatus').textContent==='فشل الدخول: بيانات الدخول غير صحيحة'");
    }

    @Test
    public void confirmationsAreShownAndAnswered() throws Exception {
        js("(setTimeout(()=>{window.__qaConfirm=confirm('FF360 QA')},0),true)");
        UiObject2 ok = device.wait(Until.findObject(By.res("android", "button1")), WAIT_MS);
        assertNotNull("no confirmation dialog", ok);
        ok.click();
        until("window.__qaConfirm===true");
        js("(setTimeout(()=>{window.__qaConfirm=confirm('FF360 QA')},0),true)");
        UiObject2 cancel = device.wait(Until.findObject(By.res("android", "button2")), WAIT_MS);
        assertNotNull("no cancel button", cancel);
        cancel.click();
        until("window.__qaConfirm===false");
    }

    @Test
    public void theOrderRingCanPlayBeforeAnyoneTouchesTheScreen() throws Exception {
        assertEquals("nobody has touched the page", "false", js("navigator.userActivation.hasBeenActive"));
        // One second of silence as a WAV file, played the way the page plays its ring: from a timer.
        js("(()=>{const n=8000,b=new Uint8Array(44+n).fill(128),d=new DataView(b.buffer),t=(o,s)=>[...s].forEach((c,i)=>b[o+i]=c.charCodeAt(0));t(0,'RIFF');d.setUint32(4,36+n,true);t(8,'WAVEfmt ');d.setUint32(16,16,true);d.setUint16(20,1,true);d.setUint16(22,1,true);d.setUint32(24,n,true);d.setUint32(28,n,true);d.setUint16(32,1,true);d.setUint16(34,8,true);t(36,'data');d.setUint32(40,n,true);const a=new Audio(URL.createObjectURL(new Blob([b],{type:'audio/wav'})));window.__qaAudio='waiting';setTimeout(()=>a.play().then(()=>{window.__qaAudio='played'},e=>{window.__qaAudio=e.name}),0);return true})()");
        until("window.__qaAudio!=='waiting'");
        assertEquals("\"played\"", js("window.__qaAudio"));
        js("(window.__qaCtx=new AudioContext(),true)");
        until("window.__qaCtx.state==='running'");
    }

    @Test
    public void aBlankPrintWindowLeavesThePageAsItIs() throws Exception {
        js("(window.__qaPage='same',setTimeout(()=>{window.__qaWindow=window.open('','_blank')},0),true)");
        UiObject2 ok = device.wait(Until.findObject(By.res("android", "button1")), WAIT_MS);
        assertNotNull("no message about printing", ok);
        ok.click();
        until("window.__qaWindow===null&&window.__qaPage==='same'&&!!document.getElementById('loginBtn')");
    }

    private void network(boolean on) throws Exception {
        for (String part : new String[] {"wifi", "data"}) device.executeShellCommand("svc " + part + (on ? " enable" : " disable"));
        long end = System.currentTimeMillis() + WAIT_MS;
        while (System.currentTimeMillis() < end) {
            boolean none = device.executeShellCommand("dumpsys connectivity").contains("Active default network: none");
            if (on != none) return;
            Thread.sleep(1000);
        }
        throw new AssertionError("the network did not turn " + (on ? "on" : "off"));
    }

    /** The app is closed, the network goes away, and the app is opened again. */
    @Test
    public void openingWithoutANetworkShowsTheOfflinePageWithThePrinterAndTheKeptSaleCode() throws Exception {
        // The same worker and the same files the page keeps when a cashier prepares a device. No sale record is made.
        js("(window.__qaKept='waiting',(async()=>{await navigator.serviceWorker.register('./sw.js');await navigator.serviceWorker.ready;const c=await caches.open('ff360-qa-offline');await c.addAll(['start','sale','queue'].map(n=>'/scripts/ff360-offline-'+n+'.mjs').concat('/scripts/ff360-thermal-print.mjs'));return 'kept'})().then(v=>{window.__qaKept=v},e=>{window.__qaKept='failed '+e.message}),true)");
        until("window.__qaKept!=='waiting'");
        assertEquals("\"kept\"", js("window.__qaKept"));
        until("!!navigator.serviceWorker.controller");
        scenario.close();
        try {
            network(false);
            scenario = ActivityScenario.launch(MainActivity.class);
            until("location.origin==='https://freshfriesz.com'&&document.readyState==='complete'&&document.title.includes('غير متصل')");
            assertEquals("true", js("typeof FF360NativePrinter.postMessage==='function'"));
            // Loaded by an inline script of the page, as offline.html does on a prepared device.
            js("(()=>{window.__qaCode='waiting';const s=document.createElement('script');s.textContent=\"import('/scripts/ff360-offline-start.mjs').then(m=>{window.__qaCode=typeof m.startOfflineSale},e=>{window.__qaCode='failed '+e.message})\";document.body.append(s);return true})()");
            until("window.__qaCode!=='waiting'");
            assertEquals("\"function\"", js("window.__qaCode"));
        } finally {
            network(true);
        }
        scenario.close();
        open();
        js("(caches.delete('ff360-qa-offline'),true)");
    }

    private String asset(String name) throws Exception {
        try (InputStream in = InstrumentationRegistry.getInstrumentation().getContext().getAssets().open(name)) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
    }

    private void press(String button) {
        UiObject2 b = device.wait(Until.findObject(By.res("android", button)), WAIT_MS);
        assertNotNull("no dialog", b);
        b.click();
    }

    private WebView page() {
        AtomicReference<WebView> out = new AtomicReference<>();
        scenario.onActivity(a -> out.set((WebView) ((ViewGroup) a.findViewById(android.R.id.content)).getChildAt(0)));
        return out.get();
    }

    /** Stops the page's process as Android does when memory runs out, and waits for the app to put a new page in its place. */
    private void losePage() throws Exception {
        WebView before = page();
        scenario.onActivity(a -> assertTrue(before.getWebViewRenderProcess().terminate()));
        for (long end = System.currentTimeMillis() + 30_000; page() == before && System.currentTimeMillis() < end; ) Thread.sleep(200);
        assertTrue("the lost page was not replaced", page() != before);
    }

    @Test
    public void aLostPageOpensAgainAndAsksWhenItIsLostTwice() throws Exception {
        js("(window.__qaPage='old',true)");
        losePage();
        until("location.origin==='https://freshfriesz.com'&&!document.body.classList.contains('ff-booting')&&!!document.getElementById('loginBtn')&&window.__qaPage===undefined&&typeof FF360NativePrinter==='object'");
        losePage();
        Thread.sleep(3000);
        assertEquals("nothing opens before the answer", "\"about:blank\"", js("location.href"));
        press("button1");
        until("location.origin==='https://freshfriesz.com'&&!!document.getElementById('loginBtn')");
    }

    @Test
    public void backAndDarkModeKeepThePage() throws Exception {
        js("(window.__qaPage='same',true)");
        String night = device.executeShellCommand("cmd uimode night");
        try {
            device.executeShellCommand("cmd uimode night " + (night.contains("yes") ? "no" : "yes"));
            Thread.sleep(3000);
            assertEquals("\"same\"", js("window.__qaPage"));
        } finally {
            device.executeShellCommand("cmd uimode night " + (night.contains("yes") ? "yes" : "no"));
        }
        device.pressBack();
        Thread.sleep(3000);
        assertEquals("\"same\"", js("window.__qaPage"));
    }

    @Test
    public void aFirstOpeningWithoutANetworkOffersToTryAgain() throws Exception {
        js("(window.__qaGone=false,navigator.serviceWorker.getRegistrations().then(r=>Promise.all(r.map(x=>x.unregister()))).then(()=>{window.__qaGone=true}),true)");
        until("window.__qaGone");
        scenario.close();
        try {
            network(false);
            scenario = ActivityScenario.launch(MainActivity.class);
            assertNotNull("no message", device.wait(Until.findObject(By.res("android", "button1")), WAIT_MS));
        } finally {
            network(true);
        }
        press("button1");
        until("location.origin==='https://freshfriesz.com'&&!!document.getElementById('loginBtn')");
    }

    private void openSaleScreen() throws Exception {
        js("(()=>{const s=document.createElement('script');s.textContent=" + org.json.JSONObject.quote(asset("offline-prepare.js")) + ";document.body.append(s);return true})()");
    }

    /**
     * The published sale code on a device prepared with synthetic answers: no account, no server call and no change
     * to the switch, which stays off. The sale is sent later to answers made up in the test, not to the real server.
     */
    @Test
    public void aSaleWithoutANetworkSurvivesALostPageAndARestartAndIsSentOnce() throws Exception {
        InstrumentationRegistry.getInstrumentation().getUiAutomation().grantRuntimePermission("com.freshfriesz.ff360.cashier", "android.permission.BLUETOOTH_CONNECT");
        js("(navigator.serviceWorker.register('./sw.js'),true)");
        until("!!navigator.serviceWorker.controller");
        openSaleScreen();
        until("window.__qaReady!==undefined");
        assertEquals("\"ready\"", js("window.__qaReady"));
        scenario.close();
        String opened = "location.origin==='https://freshfriesz.com'&&/يعمل دون إنترنت/.test(document.getElementById('ff360OfflineStatus')?.textContent)";
        String one = "document.getElementById('ff360OfflineCounts').textContent.includes('بانتظار الإرسال: 1')";
        String unlock = "(document.getElementById('ff360OfflinePin').value='%s',document.getElementById('ff360OfflineUnlock').click(),true)";
        try {
            network(false);
            scenario = ActivityScenario.launch(MainActivity.class);
            until(opened);
            js(String.format(unlock, "000001"));
            until("document.getElementById('ff360OfflinePinStatus').textContent.includes('غير صحيح')");
            assertEquals("0", js("document.querySelectorAll('[data-ff360-offline-item]').length"));
            js(String.format(unlock, "482915"));
            until("document.querySelectorAll('[data-ff360-offline-item]').length===2");
            js("(document.querySelector('[data-ff360-offline-item=m1]').click(),document.querySelector('[data-ff360-offline-item=m1]').click(),setTimeout(()=>document.getElementById('ff360OfflineSave').click(),0),true)");
            press("button1"); // "received 1100"
            until("/حُفظ البيع بالرقم المؤقت/.test(document.getElementById('ff360OfflineStatus').textContent)&&" + one);
            assertEquals("true", js("/POS-.*1100/.test(document.querySelector('[data-ff360-offline-record=pending]').textContent)"));
            // The slip goes to the paired printer, not to a browser window. The emulator has none, so nothing is sent.
            until("!!document.getElementById('ff360OfflinePrinter')&&/لا توجد أجهزة مقترنة|تعذرت قراءة الأجهزة/.test(document.getElementById('ff360OfflineStart').textContent)");
            js("(document.querySelector('[data-ff360-offline-record] [data-ff360-sheet-print]').click(),true)");
            until("document.querySelector('[data-ff360-offline-record] [role=status]').textContent==='اختر الطابعة أولًا.'");

            losePage();
            until(opened + "&&" + one);
            assertEquals("the PIN is asked again", "0", js("document.querySelectorAll('[data-ff360-offline-item]').length"));
            scenario.close();
            scenario = ActivityScenario.launch(MainActivity.class);
            until(opened + "&&" + one);
        } finally {
            network(true);
        }
        scenario.close();
        open();
        // The network is back and the same cashier signs in with a new session.
        openSaleScreen();
        until("window.__qaReady!==undefined");
        assertEquals("\"again\"", js("window.__qaReady"));
        // Sending needs only the sign-in and may start by itself; the PIN opens the sale screen, not the sending.
        assertEquals("the sale screen stays locked", "0", js("document.querySelectorAll('[data-ff360-offline-item]').length"));
        js(String.format(unlock, "482915"));
        // The reply to the first invoice is lost, so the app must ask again and must not make a second one.
        until("(document.getElementById('ff360OfflineSync').click(),document.getElementById('ff360OfflineCounts').textContent.includes('مؤكد: 1'))");
        assertEquals("\"draft,invoice_issue,draft,invoice_issue,collect\"", js("__qaServer.calls.join()"));
        assertEquals("\"collect 1100\"", js("Object.entries(__qaServer.ids).filter(([k])=>!k.startsWith('draft')&&!k.startsWith('invoice')).map(([k,v])=>k.split(' ')[0]+' '+v.amount).join()"));
        assertEquals("one draft, one invoice, one payment", "3", js("Object.keys(__qaServer.ids).length"));
        // The open sale screen holds its store, so the page is opened anew before the test data is removed.
        scenario.close();
        open();
        js("(window.__qaClean=false,Object.keys(localStorage).filter(k=>k.startsWith('ff360-offline-')).forEach(k=>localStorage.removeItem(k)),caches.delete('ff360-offline-sale-v1').then(()=>{const d=indexedDB.deleteDatabase('ff360-offline-queue');d.onsuccess=()=>{window.__qaClean=true}}),true)");
        until("window.__qaClean");
    }

    /** Answers one of Android's file screens in place of the user and keeps the request the app made. */
    private static Instrumentation.ActivityMonitor answer(String action, Uri uri, AtomicReference<Intent> asked) {
        Instrumentation.ActivityMonitor m = new Instrumentation.ActivityMonitor() {
            @Override
            public Instrumentation.ActivityResult onStartActivity(Intent intent) {
                if (!action.equals(intent.getAction())) return null;
                asked.set(intent);
                return new Instrumentation.ActivityResult(uri == null ? Activity.RESULT_CANCELED : Activity.RESULT_OK, uri == null ? null : new Intent().setData(uri));
            }
        };
        InstrumentationRegistry.getInstrumentation().addMonitor(m);
        return m;
    }

    private static Uri shared(Context app, String ending, String type) {
        ContentValues v = new ContentValues();
        v.put(MediaStore.MediaColumns.DISPLAY_NAME, "ff360-qa-" + System.nanoTime() + ending);
        v.put(MediaStore.MediaColumns.MIME_TYPE, type);
        Uri uri = app.getContentResolver().insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
        assertNotNull(uri);
        return uri;
    }

    private static byte[] read(Context app, Uri uri) throws Exception {
        try (InputStream in = app.getContentResolver().openInputStream(uri)) {
            return in.readAllBytes();
        } catch (java.io.FileNotFoundException e) {
            return new byte[0]; // nothing written yet
        }
    }

    @Test
    public void aPlainPathFromTheSaveScreenIsRefused() throws Exception {
        Context app = InstrumentationRegistry.getInstrumentation().getTargetContext();
        File mine = File.createTempFile("ff360-qa", ".csv", app.getCacheDir());
        AtomicReference<Intent> asked = new AtomicReference<>();
        Instrumentation.ActivityMonitor m = answer(Intent.ACTION_CREATE_DOCUMENT, Uri.fromFile(mine), asked);
        try {
            js(String.format(DOWNLOAD, "a.click()"));
            for (long end = System.currentTimeMillis() + 20_000; asked.get() == null && System.currentTimeMillis() < end; ) Thread.sleep(200);
            assertNotNull("no save screen", asked.get());
            Thread.sleep(2000);
            assertEquals(0, mine.length());
        } finally {
            InstrumentationRegistry.getInstrumentation().removeMonitor(m);
            mine.delete();
        }
    }

    private static final String DOWNLOAD = "(()=>{const u=URL.createObjectURL(new Blob(['\\ufeffصنف,1\\r\\n'],{type:'text/csv'})),a=document.createElement('a');a.href=u;a.download='FF360 QA.csv';%s;URL.revokeObjectURL(u);return true})()";

    @Test
    public void aReportDownloadIsSavedWhereTheUserChooses() throws Exception {
        Context app = InstrumentationRegistry.getInstrumentation().getTargetContext();
        // A detached link, as the reports page uses, then a link inside the page.
        for (String press : new String[] {"a.click()", "document.body.append(a);a.dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true}));a.remove()"}) {
            Uri chosen = shared(app, ".csv", "text/csv");
            AtomicReference<Intent> asked = new AtomicReference<>();
            Instrumentation.ActivityMonitor m = answer(Intent.ACTION_CREATE_DOCUMENT, chosen, asked);
            try {
                assertEquals("true", js(String.format(DOWNLOAD, press)));
                byte[] want = "\uFEFFصنف,1\r\n".getBytes(StandardCharsets.UTF_8);
                for (long end = System.currentTimeMillis() + WAIT_MS; read(app, chosen).length < want.length && System.currentTimeMillis() < end; ) Thread.sleep(200);
                assertNotNull("no save screen: " + press, asked.get());
                assertEquals("text/csv", asked.get().getType());
                assertEquals("FF360 QA.csv", asked.get().getStringExtra(Intent.EXTRA_TITLE));
                assertArrayEquals(want, read(app, chosen));
            } finally {
                InstrumentationRegistry.getInstrumentation().removeMonitor(m);
                app.getContentResolver().delete(chosen, null, null);
            }
        }
    }

    @Test
    public void aClosedSaveScreenLeavesTheNextSaveWorking() throws Exception {
        for (int i = 0; i < 2; i++) {
            AtomicReference<Intent> asked = new AtomicReference<>();
            Instrumentation.ActivityMonitor m = answer(Intent.ACTION_CREATE_DOCUMENT, null, asked);
            try {
                js(String.format(DOWNLOAD, "a.click()"));
                for (long end = System.currentTimeMillis() + 20_000; asked.get() == null && System.currentTimeMillis() < end; ) Thread.sleep(200);
                assertNotNull("no save screen on attempt " + i, asked.get());
                Thread.sleep(1000);
            } finally {
                InstrumentationRegistry.getInstrumentation().removeMonitor(m);
            }
        }
    }

    @Test
    public void aPickedFileReachesThePage() throws Exception {
        Context app = InstrumentationRegistry.getInstrumentation().getTargetContext();
        Uri uri = shared(app, ".png", "image/png");
        AtomicReference<Intent> asked = new AtomicReference<>();
        Instrumentation.ActivityMonitor m = answer(Intent.ACTION_GET_CONTENT, uri, asked);
        try {
            try (OutputStream out = app.getContentResolver().openOutputStream(uri)) {
                out.write("QA picture".getBytes(StandardCharsets.UTF_8));
            }
            // A real touch anywhere on the page opens the field, as a button in the page would.
            assertEquals("true", js("(()=>{const i=document.createElement('input');i.type='file';i.accept='.png,image/png,image/webp';i.onchange=async()=>{window.__qaFile=await i.files[0].text()};window.__qaTaps=0;window.addEventListener('click',e=>{if(e.target===i)return;window.__qaTaps++;e.preventDefault();e.stopImmediatePropagation();i.click()},true);return true})()"));
            Thread.sleep(1000);
            for (int i = 0; i < 5 && asked.get() == null; i++) {
                device.click(device.getDisplayWidth() / 2, device.getDisplayHeight() / 2);
                Thread.sleep(2000);
            }
            assertNotNull("no file screen after touches: " + js("window.__qaTaps"), asked.get());
            assertArrayEquals(new String[] {"image/png", "image/webp"}, asked.get().getStringArrayExtra(Intent.EXTRA_MIME_TYPES));
            until("window.__qaFile==='QA picture'");
        } finally {
            InstrumentationRegistry.getInstrumentation().removeMonitor(m);
            app.getContentResolver().delete(uri, null, null);
        }
    }

    /** Skipped until the site that serves the button is published. The session here is a stand-in: no server call succeeds with it. */
    @Test
    public void printerTestReadsThePairedDevicesThroughTheBridge() throws Exception {
        assumeTrue("printer test not published yet", "true".equals(js("!!document.getElementById('ff360PrinterTestOpen')")));
        assertEquals("hidden before sign-in", "true", js("document.getElementById('ff360PrinterTestOpen').hidden"));
        InstrumentationRegistry.getInstrumentation().getUiAutomation().grantRuntimePermission("com.freshfriesz.ff360.cashier", "android.permission.BLUETOOTH_CONNECT");
        js("(rpc=async()=>{throw Error('QA offline')},reload=async()=>{},user={id:'qa'},data={role:'cashier',branches:[],orders:[]},document.body.dataset.access='staff',true)");
        until("!document.getElementById('ff360PrinterTestOpen').hidden");
        js("(document.getElementById('ff360PrinterTestOpen').click(),true)");
        // The emulator has no paired printer: the answer comes from Android itself, and nothing can be sent.
        until("document.getElementById('ff360PrinterTest').open&&/لا توجد أجهزة مقترنة|شغّل بلوتوث|لا يدعم بلوتوث/.test(document.querySelector('#ff360PrinterTest [role=status]').textContent)");
        assertEquals("true", js("[...document.querySelectorAll('[data-ff360-printer-test]')].length===2&&[...document.querySelectorAll('[data-ff360-printer-test]')].every(b=>b.disabled)"));
    }
}
