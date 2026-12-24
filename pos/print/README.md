# Receipt printing: renderer and ESC/POS raster encoder (D3)

`escpos-raster.mjs` turns an already rendered receipt image (RGBA, like a canvas `ImageData`) into the bytes an ESC/POS thermal printer prints. Arabic is printed as an image, because printer code pages don't shape Arabic or order right-to-left text.

- Paper: 80 mm → 576 dots, 58 mm → 384 dots (203 dpi). A narrower image is centred.
- Output: `ESC @`, then `GS v 0` raster bands (8–255 rows each, default 128), then `ESC d n` feed, then an optional `GS V` cut (off by default).
- Pure module: no DOM, network, storage, invoice numbers or financial effect.
- Strict inputs: the image width must fit the paper (1–576 or 1–384 dots), and this is checked before any per-pixel buffer is allocated. Height is 1–20000 rows. A bitmap passed to `encodeRasterJob` holds one byte per dot, only `0` (paper) or `1` (ink); any other value is rejected.
- `decodeRasterJob` (tests and golden files only) accepts exactly what the encoder emits. It rejects any row width other than 48 or 72 bytes, a band of 0 or more than 255 rows, and a total height above 20000 rows, and it does so before allocating anything for that band.

```js
import { buildReceiptJob } from './escpos-raster.mjs';
const bytes = buildReceiptJob(ctx.getImageData(0, 0, 576, h), { paper: 80, dither: 'none' });
```

## Receipt renderer (`receipt-render.mjs`)

Draws a receipt model on a canvas: Arabic right to left, label on the right and value on the left, long text wrapped, 8-dot margins. The resulting image goes to `buildReceiptJob`.

- **Display only.** Every value arrives as a ready-made string (`'4,900'`, not `4900`). The renderer never computes, rounds or totals money, never assigns numbers, and reads nothing from the page, network or storage.
- **Strict model.** The model is `{ title, subtitle?, meta?[{label,value}], lines[{name, quantity, amount, notes?[]}], totals[{label, value, strong?}], footer?[] }`:
  - unknown fields are rejected;
  - strings must be 1–160 characters, with no control or direction-override characters;
  - at most 200 lines, 6 notes per line, 12 meta rows, 12 totals and 6 footer rows;
  - the receipt must be no taller than 20000 rows, the encoder's limit.
- **Values (amounts, codes, times) are drawn left to right**, so `2026-12-16 21:30` keeps its order inside the Arabic receipt.

```js
import { renderReceiptImage } from './receipt-render.mjs';
import { buildReceiptJob } from './escpos-raster.mjs';
const bytes = buildReceiptJob(renderReceiptImage(receipt, { paper: 80 }), { paper: 80 });
```

## Development receipt adapter (`receipt-model.mjs`)

`developmentReceiptModel(receipt, { asOf, branchName })` turns one receipt from the manager centre's development receipt review into the renderer model. The review comes from `ff360_pos_recent_receipts`, schema 1, `development_receipt_preview_only`. The printed content is the same as the on-screen receipt.

- **Amounts are printed exactly as the database wrote them.** Exact cent comparisons only reject an inconsistent receipt: a line that is not quantity × unit price, lines that do not add up to the subtotal, or a total that is not items plus delivery. They also reject:
  - net or uncollected amounts that disagree;
  - a refund above its collection;
  - payment methods that do not add up.
  
  On any mismatch nothing is printed. No printed value is computed.
- **`DEV-` technical numbers only.** The receipt is marked as a non-commercial development copy, not a tax invoice or proof of payment.
- **Times are printed in Asia/Aden (UTC+3)** whatever the device's time zone. The tests run under `Pacific/Kiritimati` to prove it. Both timestamps must carry an explicit zone (`Z` or `±HH:MM`) and be real calendar times: zone-less text would be read in the device's zone, so it is rejected, and `Date.parse` is not used. The check that the receipt was issued no later than the review time uses all six fraction digits (exact BigInt microseconds, so it stays exact past 2^53 for every accepted year up to 9999), so `23:00:00.000001Z` is refused against `23:00:00Z`, under any equivalent offset; only the printed minute drops the fraction.

**Not here yet (later packages):** reprint and journal rules, and printing from the cashier's own sale screen. Those need the authorised cashier/device integration and a field test on the branch printer.

**Checks:**
- `node --test pos/print/escpos-raster.test.mjs pos/print/receipt-render.test.mjs pos/print/receipt-model.test.mjs`
- `node pos/print/escpos-raster.mutants.mjs`, `node pos/print/receipt-render.mutants.mjs` and `node pos/print/receipt-model.mutants.mjs` (each mutant must fail the tests)
- `python pos/print/receipt-render-browser-qa.py`: real Chrome renders a synthetic Arabic receipt and a synthetic development receipt at 80 and 58 mm, encodes it, decodes it exactly, and writes PNGs to `receipt-render-evidence/`.

**Field test (branch staff, later, on the real printer):** print a 576-dot test pattern (border, 1-dot lines, gray ramp) and check, in this order:
1. Edges are not clipped.
2. Each 1-dot line prints once.
3. The paper feeds after printing.
4. A long receipt prints without gaps between bands.
If gaps appear, retry with `bandHeight: 24`.

## Thermal printing in the cashier app (`thermal-print.mjs`, `build-runtime.mjs`)

In the manager centre's development receipt review, each receipt gets a **«طباعة حرارية 80 ملم»** button. It appears only inside the cashier Android shell (`android/`), which injects `FF360NativePrinter`. In any other browser the page is unchanged and the bundle is never loaded.

- **The pipeline:** `developmentReceiptModel` → `renderReceiptImage` (80 mm, 576 dots) → `buildReceiptJob` (feed 4 lines, no cut command) → the shell's Bluetooth bridge. The RPP300 is a portable printer with a tear bar, so no cut command is sent. Every step validates first: an inconsistent receipt or a bad address throws before anything reaches the bridge.
- **Choosing the printer, always explicitly:** pairing happens in Android's Bluetooth settings, and Android does not say which paired devices are printers. The button lists the paired devices. The cashier picks one from a list showing each name and address, with nothing preselected even when there is only one, and then confirms. Nothing is sent without that confirmation. With no paired devices, the page explains how to pair.
- **What a success means:** the shell reports the bytes written to the Bluetooth socket. That is not proof that a receipt came out, so the status asks the cashier to check the paper. Error codes from the shell are shown in plain Arabic (Bluetooth off, not paired, connection failed, interrupted write, timeout).
- **Stale data:** the receipt, the session and the branch are re-read immediately before the job is built and sent, and again after the device list. If the review changes while the list is loading, the old controls are removed and send nothing.
- **Published file:** `pos/print/` is source only and is not published. The page loads `scripts/ff360-thermal-print.mjs`, which `node pos/print/build-runtime.mjs` generates from the five modules. Each module becomes its own function scope. Only single-line named imports and `export const`/`export function` are rewritten; any other module syntax fails the build. The bundle header lists each source's Git blob. CI runs `--check`, so a hand edit or a stale bundle fails. The P2 regression and the Worker asset allowlist pin the bundle by blob.

**Checks:**
- `node --test pos/print/thermal-print.test.mjs`: the job is 80 mm, fed and uncut. The fake bridge receives exactly the built job, invalid receipts or addresses send nothing, and the bundle equals its build and behaves the same as the sources.
- `node pos/print/thermal-print.mutants.mjs`: 13 mutants. The bundle is rebuilt from each mutant first, so behaviour kills it, not the drift check.
- `python scripts/ff360-center-qa.py`: in real Chrome, at two widths, the button is absent without the bridge. With a fake bridge it covers:
  - one device: an explicit choice is required, and confirm without a choice sends nothing;
  - several devices: nothing preselected, and the chosen device gets the job;
  - a lone non-printer device: never sent to;
  - no devices;
  - a Bluetooth error;
  - the review changing while the list is pending;
  - a stale confirm after the data changes.

**Field test (needs the owner's approval, on one branch's RPP300):** install the debug APK from the Android workflow on a branch tablet, pair the printer in Android settings, log in as manager and print one development receipt. Then check the four test-pattern points above, plus:
1. The Arabic is legible.
2. The amounts are aligned.
3. The tear bar clears the last line.

## Printer test (`printer-test.mjs`)

Inside the cashier Android shell, a signed-in manager or cashier gets **«🖨️ اختبار الطابعة»** in the top bar (`index.html`, block `ff360-printer-test`). In any other browser the block returns at once.

- **What it prints:** a fixed fake receipt titled «اختبار — ليس فاتورة», drawn by `receipt-render.mjs`, then a millimetre ruler, 1 to 3-dot lines, 1-dot vertical lines, a nine-step gray ramp, and a 2-dot frame at the edge of the 576 dots. A separate long page has 80 numbered rows (about 40 cm).
- **Same path as receipts:** `buildReceiptJob` at 80 mm, 4 feed lines, no cut, then the same bridge. The ramp is already black or white dots, so no option differs from a receipt.
- **Records nothing:** no server call, invoice, order, number or gate is involved.
- **Explicit choice:** the paired devices are listed, nothing is preselected, and a confirmation names the chosen device. The signed-in account is compared again right before sending. Sign-out closes the dialog and drops the list.

**Checks:** `thermal-print.test.mjs` and its mutants (exact dots), and `python pos/print/printer-test-ui-qa.py` (the real page with a fake bridge at two widths; it also writes both printed pages as PNG).

## Cashier sheets (`sheet-model.mjs`)

Inside the cashier Android shell, `window.print()` does nothing. There, `printSaleSheet` in `index.html` (sale preview and the copy of an issued development invoice) hands the same data to `window.ff360ThermalPrint`, which opens the printer dialog above. In a browser the print window is unchanged.

- Input: `{ title, paper: 58|80, heading, before, lines, after, foot }`; `before`/`after` are `[label, value]` pairs. A line has both prices or neither (`—` is printed when a slip has no prices).
- Values are printed as given. A long note is split between words, never cut; a sheet that cannot be printed whole is refused before the bridge.
- The printer last confirmed for a sheet is remembered on the device and preselected for the next sheet only if it is still paired. Every sheet still needs the button and the confirmation naming the printer.
- The same path prints the order preparation slip (cashier card: items, quantities and notes; no price, phone or address), the shift report and the receipt or payment voucher just confirmed by the server (manager screens). `window.ff360SheetButtons` makes the 80 and 58 mm buttons.
- A copy records nothing: no reprint counter exists yet.
