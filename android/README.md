# FF360 cashier shell for Android (D3, development only)

A thin Android app for the branch cashier tablets. It shows the existing web app (`https://freshfriesz.com/`) in a WebView and adds one thing a browser cannot do: send a receipt to the branch's paired **classic-Bluetooth thermal printer** (Rongta RPP300, 80 mm paper, 72 mm / 576-dot print width, ESC/POS).

**Status: development source and a debug build only.** There is no release signing key and no store listing. Nothing is installed anywhere by this repository. Using it in a branch needs the general manager's go-ahead and a field test on the real printer.

## What it does and does not do

- Loads only `https://freshfriesz.com` inside the app. Any other `https` link opens in the device's browser, and non-`https` navigations are dropped. Examples of links that leave the app: Google sign-in pages, which Google blocks inside WebViews; WhatsApp; maps.
- Exposes one bridge object, `FF360NativePrinter`. It is injected through `WebViewCompat.addWebMessageListener` into **main-frame pages of exactly `https://freshfriesz.com`**, never into other origins or iframes.
- The bridge can only:
  - **`list`** the devices already paired in Android's Bluetooth settings. It never scans, pairs or asks for location. Android does not say which paired devices are printers, so the page always asks the cashier to pick and confirm the device by name and address.
  - **`print`** a job to one of those paired devices. The job must be exactly the ESC/POS raster shape that `pos/print/escpos-raster.mjs` produces (`RasterJob.check`):
    - `ESC @`, then `GS v 0` raster bands of 48 or 72 bytes per row, at most 20000 rows in total;
    - then `ESC d n`, then optionally `GS V 66 0`.
    
    Text, code pages, settings commands and cash-drawer pulses are refused.
- One print at a time. Jobs are sent in 512-byte chunks with an 8 ms pause, then the link is held open briefly so the printer can drain its buffer. These timings are tuned by field test only.
- **Permissions (checked on the built APK by `tools/apk-check.py`):** `INTERNET`, `BLUETOOTH_CONNECT` (Android 12+), and the legacy `BLUETOOTH`/`BLUETOOTH_ADMIN` on Android ≤ 11. No location, no scanning, no storage. `BLUETOOTH_SCAN` is never requested, so on Android 12+ the code never touches discovery (`cancelDiscovery` needs SCAN there); below Android 12 it cancels a running discovery before connecting, which `BLUETOOTH_ADMIN` covers. `BluetoothPrinterTest` checks the guard, the source and the manifest.
- **Hardening:**
  - no cleartext traffic, no file or content access from the WebView, no mixed content, no pop-up windows;
  - app backup and device transfer are off;
  - WebView debugging is on only in debug builds.
- **Not included yet:**
  - a print button in the web app (the page side is `pos/print/native-printer.mjs`, not wired into any screen);
  - offline sales (D2);
  - downloads and file uploads inside the WebView;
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

## Field test (for the branch staff, when approved)

1. Pair the RPP300 in Android Settings → Bluetooth.
2. Install the debug APK from the workflow artifact `ff360-cashier-debug-apk`. This needs "install unknown apps" for the browser or file manager. Development only.
3. Open the app, sign in as usual, and allow "Nearby devices" when asked.
4. Print the synthetic test receipt once the print button exists, and record:
   - whether the Arabic is legible;
   - whether the 576-dot width is cut;
   - print speed;
   - any gaps between bands. If the printer drops data, reduce `CHUNK` or raise `CHUNK_PAUSE_MS`.
