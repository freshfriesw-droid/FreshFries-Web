package com.freshfriesz.ff360.cashier;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;

import java.io.ByteArrayOutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import org.junit.Test;

public class RasterJobTest {
    /** Same layout as pos/print/escpos-raster.mjs encodeRasterJob. */
    static byte[] job(int rowBytes, int height, int band, boolean cut) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        out.write(0x1b);
        out.write(0x40);
        for (int top = 0; top < height; top += band) {
            int rows = Math.min(band, height - top);
            out.write(0x1d);
            out.write(0x76);
            out.write(0x30);
            out.write(0);
            out.write(rowBytes & 0xff);
            out.write(rowBytes >> 8);
            out.write(rows & 0xff);
            out.write(rows >> 8);
            out.write(new byte[rowBytes * rows], 0, rowBytes * rows);
        }
        out.write(0x1b);
        out.write(0x64);
        out.write(4);
        if (cut) {
            out.write(0x1d);
            out.write(0x56);
            out.write(0x42);
            out.write(0);
        }
        return out.toByteArray();
    }

    @Test
    public void acceptsEncoderShapes() {
        assertEquals(446, RasterJob.check(job(72, 446, 24, false)));
        assertEquals(479, RasterJob.check(job(48, 479, 255, true)));
        assertEquals(RasterJob.MAX_HEIGHT, RasterJob.check(job(72, RasterJob.MAX_HEIGHT, 255, true)));
    }

    @Test
    public void acceptsTheGoldenJobsFromTheJavaScriptEncoder() throws Exception {
        // Written by `node android/tools/golden-job.mjs`; CI sets FF360_GOLDEN_REQUIRED=1 so they cannot be skipped there.
        Path dir = Paths.get(System.getProperty("user.dir")).resolve("../build/golden").normalize();
        boolean present = Files.exists(dir.resolve("receipt-80.bin")) && Files.exists(dir.resolve("receipt-58.bin"));
        if ("1".equals(System.getenv("FF360_GOLDEN_REQUIRED"))) org.junit.Assert.assertTrue("golden jobs missing", present);
        org.junit.Assume.assumeTrue("golden jobs not generated", present);
        assertEquals(446, RasterJob.check(Files.readAllBytes(dir.resolve("receipt-80.bin"))));
        assertEquals(479, RasterJob.check(Files.readAllBytes(dir.resolve("receipt-58.bin"))));
    }

    private static void refused(String reason, byte[] b) {
        IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> RasterJob.check(b));
        assertEquals(reason, e.getMessage());
    }

    @Test
    public void refusesEverythingElse() {
        byte[] good = job(72, 30, 24, true);
        refused("too_short", null);
        refused("too_short", new byte[] {0x1b, 0x40});
        byte[] b;
        b = good.clone(); b[1] = 0x41; refused("no_init", b);
        b = good.clone(); b[4] = 0x31; refused("band_mode", b);
        b = good.clone(); b[5] = 1; refused("band_mode", b);
        b = good.clone(); b[6] = 64; refused("band_width", b);
        refused("band_width_changed", concatBands(job(72, 24, 24, false), job(48, 6, 24, false)));
        b = good.clone(); b[8] = 0; refused("band_rows", b);
        refused("no_band", new byte[] {0x1b, 0x40, 0x1b, 0x64, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0});
        b = job(72, 30, 24, false); refused("no_feed", java.util.Arrays.copyOf(b, b.length - 3));
        b = job(72, 30, 24, false); b[b.length - 2] = 0x65; refused("no_feed", b);
        b = java.util.Arrays.copyOf(good, good.length + 1); refused("trailing_bytes", b);
        b = good.clone(); b[b.length - 2] = 0x41; refused("trailing_bytes", b);
        // A cash-drawer pulse (ESC p) or text after the raster is not a receipt job.
        byte[] drawer = java.util.Arrays.copyOf(job(72, 30, 24, false), job(72, 30, 24, false).length + 5);
        System.arraycopy(new byte[] {0x1b, 0x70, 0, 25, (byte) 250}, 0, drawer, drawer.length - 5, 5);
        refused("trailing_bytes", drawer);
        // Four trailing bytes that only look like the partial cut (GS V 66 0) are refused too.
        for (byte[] tail : new byte[][] {{0x1b, 0x56, 0x42, 0}, {0x1d, 0x57, 0x42, 0}, {0x1d, 0x56, 0x41, 0}, {0x1d, 0x56, 0x42, 1}}) {
            byte[] t = job(72, 30, 24, true);
            System.arraycopy(tail, 0, t, t.length - 4, 4);
            refused("trailing_bytes", t);
        }
        byte[] truncated = java.util.Arrays.copyOf(job(72, 200, 100, false), 2 + 8 + 72 * 50);
        refused("truncated_band", truncated);
    }

    @Test
    public void refusesJobsTallerThanTheEncoderLimit() {
        refused("too_tall", job(48, RasterJob.MAX_HEIGHT + 1, 255, false));
    }

    /** First job's init + bands, then the second job's bands + feed. */
    private static byte[] concatBands(byte[] first, byte[] second) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        out.write(first, 0, first.length - 3);
        out.write(second, 2, second.length - 2);
        return out.toByteArray();
    }

    /** Picture bytes in order, without the band headers; a white band one byte wide counts as full white rows. */
    private static byte[] picture(byte[] b, int maxRows, int width) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        int o = 2;
        while ((b[o] & 0xff) == 0x1d && b[o + 1] == 0x76) {
            int rows = b[o + 6] & 0xff;
            org.junit.Assert.assertTrue("rows " + rows, rows <= maxRows);
            int rowBytes = b[o + 4] & 0xff;
            int n = rowBytes * rows;
            if (rowBytes == 1) {
                for (int k = 0; k < n; k++) assertEquals(0, b[o + 8 + k]);
                out.write(new byte[width * rows], 0, width * rows);
            } else {
                assertEquals(width, rowBytes);
                out.write(b, o + 8, n);
            }
            o += 8 + n;
        }
        out.write(b, o, b.length - o); // feed and cut
        return out.toByteArray();
    }

    @Test
    public void smallBandsKeepThePictureFeedAndCut() {
        for (int[] c : new int[][] {{72, 750, 128, 0}, {48, 479, 255, 1}, {72, 24, 24, 1}, {72, 1, 1, 0}, {72, 25, 25, 0}}) {
            byte[] b = job(c[0], c[1], c[2], c[3] == 1);
            // Fill the picture with every byte value, including ones that look like commands.
            for (int o = 2, i = 0; (b[o] & 0xff) == 0x1d && b[o + 1] == 0x76; ) {
                int n = (b[o + 4] & 0xff) * (b[o + 6] & 0xff);
                for (int k = 0; k < n; k++) b[o + 8 + k] = (byte) (i++ * 31 + i / 256);
                o += 8 + n;
            }
            byte[] before = b.clone();
            byte[] small = RasterJob.withBands(b, 24);
            org.junit.Assert.assertArrayEquals(picture(b, 255, c[0]), picture(small, 24, c[0]));
            org.junit.Assert.assertArrayEquals(before, b);
        }
        byte[] good = job(72, 30, 24, false);
        // Mostly white page: every fiftieth row has ink, so white gaps are longer than one band. The picture is the same and far fewer bytes are sent.
        byte[] page = job(72, 1000, 128, true);
        for (int o = 2, row = 0; (page[o] & 0xff) == 0x1d && page[o + 1] == 0x76; ) {
            int rows = page[o + 6] & 0xff;
            for (int k = 0; k < rows; k++, row++) {
                java.util.Arrays.fill(page, o + 8 + 72 * k, o + 8 + 72 * (k + 1), (byte) 0);
                if (row % 50 == 0) page[o + 8 + 72 * k + 71] = 1;
            }
            o += 8 + 72 * rows;
        }
        byte[] light = RasterJob.withBands(page, 24);
        org.junit.Assert.assertArrayEquals(picture(page, 255, 72), picture(light, 24, 72));
        org.junit.Assert.assertTrue("bytes " + light.length, light.length < page.length / 5);
        assertThrows(IllegalArgumentException.class, () -> RasterJob.withBands(good, 0));
        assertThrows(IllegalArgumentException.class, () -> RasterJob.withBands(good, 256));
        assertThrows(IllegalArgumentException.class, () -> RasterJob.withBands(java.util.Arrays.copyOf(good, good.length - 1), 24));
    }
}
