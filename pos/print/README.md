# Receipt printing: ESC/POS raster encoder (D3, #369)

`escpos-raster.mjs` turns an already rendered receipt image (RGBA, like a canvas `ImageData`) into the bytes an ESC/POS thermal printer prints. Arabic is printed as an image, because printer code pages don't shape Arabic or order right-to-left text.

- Paper: 80 mm → 576 dots, 58 mm → 384 dots (203 dpi). A narrower image is centred.
- Output: `ESC @`, then `GS v 0` raster bands (8–255 rows each, default 128), then `ESC d n` feed, then an optional `GS V` cut (off by default).
- Pure module: no DOM, network, storage, invoice numbers or financial effect.

```js
import { buildReceiptJob } from './escpos-raster.mjs';
const bytes = buildReceiptJob(ctx.getImageData(0, 0, 576, h), { paper: 80, dither: 'none' });
```

**Not here yet (later packages):** rendering the receipt, the Bluetooth transport in the Android shell, reprint and journal rules.

**Checks:** `node --test pos/print/escpos-raster.test.mjs` and `node pos/print/escpos-raster.mutants.mjs` (each mutant must fail the tests).

**Field test (branch staff, later, on the real printer):** print a 576-dot test pattern (border, 1-dot lines, gray ramp) and check, in this order:
1. Edges are not clipped.
2. Each 1-dot line prints once.
3. The paper feeds after printing.
4. A long receipt prints without gaps between bands.
If gaps appear, retry with `bandHeight: 24`.
