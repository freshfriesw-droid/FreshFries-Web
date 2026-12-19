// D3: print one development receipt on the paired thermal printer through the cashier
// Android shell. Receipt review data -> renderer model -> RGBA image -> ESC/POS raster -> bridge.
// Outside the shell `thermalPrinter()` returns null and the page offers nothing new.
// Every step validates its input and throws before anything is sent to the printer.
import { buildReceiptJob } from './escpos-raster.mjs';
import { renderReceiptImage } from './receipt-render.mjs';
import { developmentReceiptModel } from './receipt-model.mjs';
import { createNativePrinter, nativePrinterBridge } from './native-printer.mjs';

export const THERMAL_PAPER = 80; // Rongta RPP300 in all three branches: 80 mm roll, 576 dots
export const THERMAL_FEED_LINES = 4;
// The RPP300 is a portable printer with a tear bar, so no cut command is sent.
export const THERMAL_CUT = false;

function fail(message) {
  throw new TypeError('thermal print: ' + message);
}

/** The ESC/POS job for one development receipt. Pure apart from the canvas. */
export function developmentReceiptJob(r, { asOf, branchName, paper = THERMAL_PAPER, createCanvas } = {}) {
  if (paper !== 80 && paper !== 58) fail('paper must be 80 or 58');
  const model = developmentReceiptModel(r, { asOf, branchName });
  const image = renderReceiptImage(model, { paper, createCanvas });
  return buildReceiptJob(image, { paper, feedLines: THERMAL_FEED_LINES, cut: THERMAL_CUT });
}

/**
 * A printer session inside the Android shell, or null in any other browser.
 * `scope` and `timeoutMs` are injectable for tests.
 */
export function thermalPrinter({ scope = globalThis, timeoutMs } = {}) {
  const bridge = nativePrinterBridge(scope);
  if (!bridge) return null;
  const client = createNativePrinter({ bridge, timeoutMs });
  return {
    /** Paired printers, as Android reports them. */
    list: () => client.list(),
    /** Builds the job first, so an invalid receipt never reaches the bridge. Resolves with bytes written. */
    async printDevelopmentReceipt(address, r, options = {}) {
      const job = developmentReceiptJob(r, options);
      return client.print(address, job);
    },
  };
}
