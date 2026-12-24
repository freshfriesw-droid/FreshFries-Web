package com.freshfriesz.ff360.cashier;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;

import java.nio.charset.StandardCharsets;
import java.util.Base64;
import org.json.JSONException;
import org.json.JSONObject;
import org.junit.Test;

public class PageFileTest {
    private static String message(String name, byte[] data) {
        try {
            return new JSONObject().put("v", 1).put("name", name).put("data", Base64.getEncoder().encodeToString(data)).toString();
        } catch (JSONException e) {
            throw new AssertionError(e);
        }
    }

    private static void refused(String reason, String message) {
        assertEquals(reason, assertThrows(IllegalArgumentException.class, () -> PageFile.parse(message)).getMessage());
    }

    @Test
    public void keepsTheBytesAndSetsTheTypeFromTheName() {
        byte[] data = "\uFEFFالصنف,1\r\n".getBytes(StandardCharsets.UTF_8);
        PageFile f = PageFile.parse(message("FreshFries_Rewards_2026-12-01.csv", data));
        assertEquals("FreshFries_Rewards_2026-12-01.csv", f.name);
        assertEquals("text/csv", f.type);
        assertArrayEquals(data, f.data);
        assertEquals("application/pdf", PageFile.parse(message("a.pdf", data)).type);
        assertEquals("application/json", PageFile.parse(message("a.json", data)).type);
        assertEquals("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", PageFile.parse(message("a.xlsx", data)).type);
    }

    @Test
    public void theNameCannotPointElsewhereOrBeAnotherType() {
        assertEquals(".._.._x_y.csv", PageFile.parse(message("../../x\u202Ey.csv", new byte[1])).name);
        for (String bad : new String[] {"", "csv", ".csv", "app.apk", "x.csv.html", "x.CSV ", "x".repeat(120) + ".csv"}) refused("bad_name", message(bad, new byte[1]));
    }

    @Test
    public void emptyOversizeAndMalformedAreRefused() {
        refused("bad_data", message("a.csv", new byte[0]));
        refused("bad_data", message("a.csv", new byte[PageFile.MAX_BYTES + 1]));
        assertEquals(PageFile.MAX_BYTES, PageFile.parse(message("a.csv", new byte[PageFile.MAX_BYTES])).data.length);
        refused("bad_data", "{\"v\":1,\"name\":\"a.csv\",\"data\":\"%%\"}");
        refused("bad_request", null);
        refused("bad_request", "x");
        refused("bad_request", "{\"v\":1,\"name\":\"a.csv\"}");
        refused("bad_request", "{\"v\":1,\"name\":\"a.csv\",\"data\":\"YQ==\",\"path\":\"/sdcard\"}");
        refused("bad_version", "{\"v\":\"1\",\"name\":\"a.csv\",\"data\":\"YQ==\"}");
        refused("bad_request", " ".repeat(PageFile.MAX_MESSAGE_CHARS + 1));
    }
}
