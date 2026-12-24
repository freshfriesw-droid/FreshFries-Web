package com.freshfriesz.ff360.cashier;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertTrue;
import static org.junit.Assume.assumeTrue;

import android.view.ViewGroup;
import android.webkit.WebView;
import androidx.test.core.app.ActivityScenario;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.runner.AndroidJUnit4;
import androidx.test.uiautomator.By;
import androidx.test.uiautomator.UiDevice;
import androidx.test.uiautomator.UiObject2;
import androidx.test.uiautomator.Until;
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
        until("document.getElementById('loginStatus').textContent.startsWith('فشل الدخول')");
        // The server's own refusal, not a network, script or popup failure.
        assertEquals("true", js("(client.auth.signInWithPassword({email:'qa.emulator.no.such.user@users.freshfriesz.com',password:'not-a-password'}).then(r=>window.__qaAuth=r.error?.code||String(r.error?.status)),true)"));
        until("window.__qaAuth==='invalid_credentials'");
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
