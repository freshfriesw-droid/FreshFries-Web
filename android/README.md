# FF360 cashier shell for Android (D3, development only)

A thin Android app for the branch cashier tablets. It shows the existing web app (`https://freshfriesz.com/`) in a WebView and adds one thing a browser cannot do: send a receipt to the branch's paired **classic-Bluetooth thermal printer** (Rongta RPP300, 80 mm paper, 72 mm / 576-dot print width, ESC/POS).

**Status: development source and a debug build only.** There is no release signing key and no store listing. Nothing is installed anywhere by this repository. Using it in a branch needs the general manager's go-ahead and a field test on the real printer.

## What it does and does not do

- Loads only `https://freshfriesz.com` inside the app. Any other `https` link opens in the device's browser, and non-`https` navigations are dropped. Examples of links that leave the app: Google sign-in pages, which Google blocks inside WebViews; WhatsApp; maps.
- Exposes one printer bridge object, `FF360NativePrinter`. It is injected through `WebViewCompat.addWebMessageListener` into **main-frame pages of exactly `https://freshfriesz.com`**, never into other origins or iframes.
- The bridge can only:
  - **`list`** the devices already paired in Android's Bluetooth settings. It never scans, pairs or asks for location. Android does not say which paired devices are printers, so the page always asks the cashier to pick and confirm the device by name and address.
  - **`print`** a job to one of those paired devices. The job must be exactly the ESC/POS raster shape that `pos/print/escpos-raster.mjs` produces (`RasterJob.check`):
    - `ESC @`, then `GS v 0` raster bands of 48 or 72 bytes per row, at most 20000 rows in total;
    - then `ESC d n`, then optionally `GS V 66 0`.

    Text, code pages, settings commands and cash-drawer pulses are refused.
- One print at a time. After the check the shell splits the picture into bands of 24 rows and sends it in 256-byte chunks at no more than 9000 bytes per second, then holds the link open for 2.5 seconds so the printer can drain its buffer. The first field test (24 Dec 2026, an old RPP300, about 60 KB/s) lost data and printed part of the picture as text. These timings are tuned by field test only.
- **Permissions (checked on the built APK by `tools/apk-check.py`):** `INTERNET`, `BLUETOOTH_CONNECT` (Android 12+), and the legacy `BLUETOOTH`/`BLUETOOTH_ADMIN` on Android ≤ 11. No location, no scanning, no storage. `BLUETOOTH_SCAN` is never requested, so on Android 12+ the code never touches discovery (`cancelDiscovery` needs SCAN there); below Android 12 it cancels a running discovery before connecting, which `BLUETOOTH_ADMIN` covers. `BluetoothPrinterTest` checks the guard, the source and the manifest.
- **Hardening:**
  - no cleartext traffic, no file or content access from the WebView, no mixed content, no pop-up windows;
  - app backup and device transfer are off;
  - WebView debugging is on only in debug builds.
- **Dialogs:** the shell sets the default `WebChromeClient`, so the web app's own confirmations are shown. Without it Android answers every `confirm()` with "no" and shows nothing. Camera, microphone, location and new-window requests stay denied.
- **New-order ring (version 0.4.0):** the page may play its ring before anyone touches the screen, and the screen stays on while the app is open in front. The page rings only while it is visible; there are no notifications while the app is closed.
- **Files (version 0.4.0):** a report the web app downloads (CSV, Excel, PDF or JSON, up to 16 MB) opens Android's own save screen, and the user chooses the place. A file field in the page opens Android's own file screen. The app reads and writes only the file the user chose and has no storage permission. `res/raw/page_files.js` hands the download to `FF360NativeFiles`, which exists only on the app's own origin; `PageFile` checks the name, type and size. The PDF preview inside a page is not shown by Android's WebView: save the PDF and open it. The orders report's A4 print window is not available in the app; a message says to use the device's browser.
- **Keeping the page open (version 0.5.0):**
  - if Android stops the page's process, the page opens again by itself, and a second loss within a minute asks first. Before, the whole app closed;
  - connecting a keyboard, barcode reader or mouse, and the automatic dark mode, no longer reload the page;
  - Back on the first page puts the app in the background instead of closing it;
  - with no network on a device that never opened the system, an Arabic message offers to try again.
- **Sign-in:** staff sign in with user name, e-mail or phone number and password. That form works inside the app (checked on an emulator in CI). Google sign-in is not used for staff.
- **Printing from the web app:** the printer test (below) for a signed-in manager or cashier, and the manager's development receipt review.
- **Not included yet:**
  - offline sales: the code is in the web app and works inside the shell with synthetic data (checked on an emulator), but it is switched off;
  - a release signing key;
  - updates through a store.

## Bridge protocol v1

The page sends JSON strings with `FF360NativePrinter.postMessage(...)` and listens for `message` events. `pos/print/native-printer.mjs` wraps this.

```text
→ {"v":1,"id":"r1","op":"list"}
← {"v":1,"id":"r1","ok":true,"printers":[{"name":"RPP300","address":"00:11:22:AA:BB:CC"}]}
→ {"v":1,"id":"r2","op":"print","address":"00:11:22:AA:BB:CC","job":"<base64 of buildReceiptJob bytes>"}
← {"v":1,"id":"r2","ok":true,"printed":32149}
← {"v":1,"id":"r3","ok":false,"error":"not_paired"}
```

**Error codes:**
- `bad_request`, `bad_version`, `bad_op`, `bad_address`, `invalid_job`, `bad_origin`;
- `permission_required` (Android asked the cashier to allow nearby devices; retry);
- `bluetooth_unavailable`, `bluetooth_off`, `not_paired`, `busy`;
- `connect_failed`, `write_failed`, `internal`.

## Build and checks

Requirements: JDK 17+, Android SDK platform 35 and build-tools 35.0.0, Gradle 8.14.3. CI: `.github/workflows/ff360-android-shell-qa.yml`.

**Dependencies:**
- Dependencies are resolved from Google's Maven, then Google's official Maven Central mirror, which avoids Maven Central's HTTP 429 on shared runners, then Maven Central.
- **Every artifact is pinned by sha256 in `gradle/verification-metadata.xml`**, so a different file from any host fails the build. After a deliberate dependency change, regenerate the file with `gradle --write-verification-metadata sha256 testDebugUnitTest assembleDebug lintDebug` and review its diff.

```sh
node android/tools/golden-job.mjs              # golden jobs from the real JavaScript encoder
cd android && gradle testDebugUnitTest assembleDebug lintDebug
cd .. && python3 android/tools/mutants.py       # every validator mutant must fail the tests
python3 android/tools/apk-check.py android/app/build/outputs/apk/debug/app-debug.apk
node --test pos/print/native-printer.test.mjs   # page-side client against a fake bridge
```

CI also runs `gradle connectedDebugAndroidTest` on an Android 14 emulator: the installed app opens the published site, the bridge is present, a sign-in with a user that does not exist is refused by the server, confirmations are shown and answered, the printer test reads the paired devices from Android, and a sale on a prepared device is saved without a network and is still there after the page's process is stopped and after the app is opened again.

## Field test (for the branch staff, when approved)

1. Pair the RPP300 in Android Settings → Bluetooth.
2. Install the debug APK from the workflow artifact `ff360-cashier-debug-apk`. This needs "install unknown apps" for the browser or file manager. Development only. Each build has its own debug signature, so uninstall an older copy first.
3. Open the app, sign in as manager or cashier, and press **«اختبار الطابعة»** in the top bar. Allow "Nearby devices" when asked, then press **«قراءة الأجهزة المقترنة»** again.
4. Choose the printer by name and address, press **«طباعة إيصال اختبار»** and confirm. The page says «اختبار — ليس فاتورة» and nothing is recorded. Check:
   - the frame is complete on all four sides (the 576-dot width is not cut);
   - each thin line is visible once, and the gray blocks get darker step by step;
   - the Arabic is legible and the numbers are in order.
5. Press **«طباعة نموذج طويل»** (about 40 cm). The rows count from 1 to 80 and the side lines have no gaps. If the printer drops data (symbols such as `UUUU` or `êêêê` instead of the picture), reduce `BYTES_PER_SECOND`. Note the print speed.

Field result, 25 Dec 2026: at 9000 bytes a second both pages were complete and without symbols, but slow. Since 0.6.0 white rows are sent one byte wide (the paper moves by the same rows) and the rate is 12000. Both pages need one new print to confirm it.
