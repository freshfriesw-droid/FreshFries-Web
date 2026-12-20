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

**Not here yet (later packages):** a print button in the centre, the Bluetooth transport in the Android shell, and reprint and journal rules. Those need the authorised cashier/device integration and a field test on the branch printer.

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
