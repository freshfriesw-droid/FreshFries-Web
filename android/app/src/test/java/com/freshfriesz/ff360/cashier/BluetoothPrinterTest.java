package com.freshfriesz.ff360.cashier;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import org.junit.Test;

/** The CONNECT-only path: on Android 12+ the printer code must not need BLUETOOTH_SCAN. */
public class BluetoothPrinterTest {
    private static String read(String path) throws IOException {
        return new String(Files.readAllBytes(Paths.get(path)), StandardCharsets.UTF_8);
    }

    @Test
    public void discoveryIsCancelledOnlyWhereBluetoothAdminCovers() {
        for (int sdk = 26; sdk <= 30; sdk++) assertTrue("API " + sdk, BluetoothPrinter.cancelsDiscovery(sdk));
        for (int sdk = 31; sdk <= 36; sdk++) assertFalse("API " + sdk, BluetoothPrinter.cancelsDiscovery(sdk));
    }

    @Test
    public void onlyTheGuardedCancelTouchesDiscovery() throws IOException {
        String src = read("src/main/java/com/freshfriesz/ff360/cashier/BluetoothPrinter.java");
        String guarded = "if (cancelsDiscovery(Build.VERSION.SDK_INT)) adapter.cancelDiscovery();";
        assertEquals(1, src.split("cancelDiscovery\\(\\)", -1).length - 1);
        assertTrue(src.contains(guarded));
        for (String scan : new String[] {"startDiscovery", "isDiscovering", "getBluetoothLeScanner", "BLUETOOTH_SCAN"}) {
            assertFalse(scan, src.contains(scan + "("));
        }
    }

    @Test
    public void manifestRequestsConnectButNeverScan() throws IOException {
        String manifest = read("src/main/AndroidManifest.xml");
        assertTrue(manifest.contains("android.permission.BLUETOOTH_CONNECT"));
        assertFalse(manifest.contains("BLUETOOTH_SCAN"));
        assertTrue(manifest.contains("android:name=\"android.permission.BLUETOOTH_ADMIN\" android:maxSdkVersion=\"30\""));
    }

    @Test
    public void sendingIsPacedForAnOldPrinter() throws IOException {
        assertEquals(0, BluetoothPrinter.dueMillis(0));
        assertEquals(1000, BluetoothPrinter.dueMillis(9000));
        // A job at the size limit must not overflow, and a 35 cm page stays under the page's 90 s limit.
        assertTrue(BluetoothPrinter.dueMillis(RasterJob.MAX_BYTES) > 100000);
        assertTrue(BluetoothPrinter.dueMillis(230000) + BluetoothPrinter.DRAIN_MS < 30000);
        String src = read("src/main/java/com/freshfriesz/ff360/cashier/BluetoothPrinter.java");
        assertTrue(src.contains("byte[] data = RasterJob.withBands(job, BAND_ROWS);"));
        assertTrue(src.contains("long wait = dueMillis(o + n) - (System.nanoTime() - start) / 1000000L;"));
        assertTrue(src.contains("if (wait > 0) Thread.sleep(wait);"));
    }
}
