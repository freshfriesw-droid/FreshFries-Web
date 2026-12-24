// D3: print one development receipt on the paired thermal printer through the cashier
// Android shell. Receipt review data -> renderer model -> RGBA image -> ESC/POS raster -> bridge.
// Outside the shell `thermalPrinter()` returns null and the page offers nothing new.
// Every step validates its input and throws before anything is sent to the printer.
import { buildReceiptJob } from './escpos-raster.mjs';
import { renderReceiptImage } from './receipt-render.mjs';
import { developmentReceiptModel } from './receipt-model.mjs';
import { printerTestImage } from './printer-test.mjs';
import { sheetModel } from './sheet-model.mjs';
import { createNativePrinter, nativePrinterBridge } from './native-printer.mjs';

export const THERMAL_PAPER = 80; // Rongta RPP300 in all three branches: 80 mm roll, 576 dots
export const THERMAL_FEED_LINES = 4;
// The RPP300 is a portable printer with a tear bar, so no cut command is sent.
export const THERMAL_CUT = false;

function fail(message) {
  throw new TypeError('thermal print: ' + message);
}

function checkPaper(paper) {
  if (paper !== 80 && paper !== 58) fail('paper must be 80 or 58');
}

/** The ESC/POS job for one development receipt. Pure apart from the canvas. */
export function developmentReceiptJob(r, { asOf, branchName, paper = THERMAL_PAPER, createCanvas } = {}) {
  checkPaper(paper);
  const model = developmentReceiptModel(r, { asOf, branchName });
  const image = renderReceiptImage(model, { paper, createCanvas });
  return buildReceiptJob(image, { paper, feedLines: THERMAL_FEED_LINES, cut: THERMAL_CUT });
}

/** The ESC/POS job for a printer test page ('short' or 'long'): same raster, feed and no cut as receipts. */
export function printerTestJob(kind, { at, paper = THERMAL_PAPER, createCanvas } = {}) {
  checkPaper(paper);
  return buildReceiptJob(printerTestImage(kind, { paper, at, createCanvas }), { paper, feedLines: THERMAL_FEED_LINES, cut: THERMAL_CUT });
}

/** The ESC/POS job for one cashier sheet, on the paper width the sheet names. */
export function sheetJob(sheet, { createCanvas } = {}) {
  const model = sheetModel(sheet);
  checkPaper(sheet.paper);
  return buildReceiptJob(renderReceiptImage(model, { paper: sheet.paper, createCanvas }), { paper: sheet.paper, feedLines: THERMAL_FEED_LINES, cut: THERMAL_CUT });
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
    /** Builds the whole sheet first, so an invalid one never reaches the bridge. */
    async printSheet(address, sheet, options = {}) {
      const job = sheetJob(sheet, options);
      return client.print(address, job);
    },
    /** Sends one synthetic test page. Nothing is read from or written to the system. */
    async printTest(address, kind, options = {}) {
      const job = printerTestJob(kind, options);
      return client.print(address, job);
    },
  };
}
