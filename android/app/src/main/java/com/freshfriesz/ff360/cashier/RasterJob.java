package com.freshfriesz.ff360.cashier;

/**
 * Structural check of an ESC/POS job before it reaches a printer. Only the exact shape that
 * pos/print/escpos-raster.mjs emits is accepted:
 * ESC @, one or more GS v 0 (m = 0) raster bands of 48 or 72 bytes per row and 1..255 rows
 * (same width throughout, at most 20000 rows in total), ESC d n, and optionally GS V 66 0.
 * Anything else (text, code pages, cash-drawer pulses, settings commands) is refused, so the
 * page can print receipts and nothing more.
 */
public final class RasterJob {
    public static final int MAX_HEIGHT = 20000;
    public static final int MAX_BAND = 255;
    public static final int MAX_BYTES = 2 + (MAX_HEIGHT * 8) + 72 * MAX_HEIGHT + 3 + 4;

    private static final int ESC = 0x1b, GS = 0x1d;

    private RasterJob() {}

    /** Returns the printed height in dot rows, or throws IllegalArgumentException with a short reason. */
    public static int check(byte[] job) {
        if (job == null || job.length < 2 + 8 + 48 + 3) throw new IllegalArgumentException("too_short");
        if (job.length > MAX_BYTES) throw new IllegalArgumentException("too_large");
        int o = 0;
        if (u(job, o) != ESC || u(job, o + 1) != 0x40) throw new IllegalArgumentException("no_init");
        o += 2;
        int rowBytes = 0, height = 0;
        while (o < job.length && u(job, o) == GS && o + 1 < job.length && u(job, o + 1) == 0x76) {
            if (o + 8 > job.length) throw new IllegalArgumentException("truncated_band");
            if (u(job, o + 2) != 0x30 || u(job, o + 3) != 0) throw new IllegalArgumentException("band_mode");
            int rb = u(job, o + 4) | (u(job, o + 5) << 8);
            int rows = u(job, o + 6) | (u(job, o + 7) << 8);
            if (rb != 48 && rb != 72) throw new IllegalArgumentException("band_width");
            if (rowBytes != 0 && rb != rowBytes) throw new IllegalArgumentException("band_width_changed");
            if (rows < 1 || rows > MAX_BAND) throw new IllegalArgumentException("band_rows");
            if (height + rows > MAX_HEIGHT) throw new IllegalArgumentException("too_tall");
            rowBytes = rb;
            o += 8;
            long end = (long) o + (long) rb * rows;
            if (end > job.length) throw new IllegalArgumentException("truncated_band");
            o = (int) end;
            height += rows;
        }
        if (height == 0) throw new IllegalArgumentException("no_band");
        if (o + 3 > job.length || u(job, o) != ESC || u(job, o + 1) != 0x64) throw new IllegalArgumentException("no_feed");
        o += 3;
        if (o < job.length) {
            if (job.length - o != 4 || u(job, o) != GS || u(job, o + 1) != 0x56 || u(job, o + 2) != 0x42 || u(job, o + 3) != 0) {
                throw new IllegalArgumentException("trailing_bytes");
            }
            // Exactly four bytes remained, so the job ends here.
        }
        return height;
    }

    /** Fewer white rows than this are not worth a command of their own. */
    private static final int MIN_WHITE = 4;

    /**
     * The same picture, feed and cut with at most `rows` rows per raster band, so a printer with a small
     * buffer takes it in small steps. White rows go out as a band one byte wide: the paper moves by exactly
     * the same rows, without sending a full line of zeros for each. Shorter gaps stay inside the picture, so
     * letters are not cut into many small commands. The job is checked first.
     */
    public static byte[] withBands(byte[] job, int rows) {
        if (rows < 1 || rows > MAX_BAND) throw new IllegalArgumentException("band_rows");
        check(job);
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream(job.length + job.length / 64);
        out.write(job, 0, 2);
        int o = 2;
        while (u(job, o) == GS && u(job, o + 1) == 0x76) {
            int rb = u(job, o + 4) | (u(job, o + 5) << 8);
            int left = u(job, o + 6) | (u(job, o + 7) << 8);
            int from = o + 8;
            while (left > 0) {
                int blank = whiteRows(job, from, rb, left);
                boolean white = blank >= MIN_WHITE;
                int n = white ? Math.min(rows, blank) : 1;
                while (!white && n < Math.min(rows, left)
                        && whiteRows(job, from + rb * n, rb, Math.min(MIN_WHITE, left - n)) < MIN_WHITE) n++;
                out.write(job, o, 4);
                out.write(white ? 1 : rb);
                out.write(0);
                out.write(n);
                out.write(0);
                if (white) out.write(new byte[n], 0, n);
                else out.write(job, from, rb * n);
                from += rb * n;
                left -= n;
            }
            o = from;
        }
        out.write(job, o, job.length - o);
        return out.toByteArray();
    }

    /** How many of the next `left` rows, from here on, have no ink at all. */
    private static int whiteRows(byte[] b, int from, int rowBytes, int left) {
        for (int i = 0; i < rowBytes * left; i++) if (b[from + i] != 0) return i / rowBytes;
        return left;
    }

    private static int u(byte[] b, int i) {
        return b[i] & 0xff;
    }
}
