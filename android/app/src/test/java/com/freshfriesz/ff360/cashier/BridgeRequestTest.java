package com.freshfriesz.ff360.cashier;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertThrows;

import java.util.Base64;
import org.junit.Test;

public class BridgeRequestTest {
    private static final byte[] JOB = RasterJobTest.job(72, 30, 24, true);
    private static final String B64 = Base64.getEncoder().encodeToString(JOB);

    private static String print(String id, String address, String job) {
        return "{\"v\":1,\"id\":\"" + id + "\",\"op\":\"print\",\"address\":\"" + address + "\",\"job\":\"" + job + "\"}";
    }

    @Test
    public void parsesList() {
        BridgeRequest r = BridgeRequest.parse("{\"v\":1,\"id\":\"r-1\",\"op\":\"list\"}");
        assertEquals("r-1", r.id);
        assertEquals("list", r.op);
        assertNull(r.address);
        assertNull(r.job);
    }

    @Test
    public void parsesPrint() {
        BridgeRequest r = BridgeRequest.parse(print("p_2", "00:11:22:AA:BB:CC", B64));
        assertEquals("print", r.op);
        assertEquals("00:11:22:AA:BB:CC", r.address);
        assertArrayEquals(JOB, r.job);
    }

    private static void refused(String reason, String message) {
        IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> BridgeRequest.parse(message));
        assertEquals(reason, e.getMessage());
    }

    @Test
    public void refusesMalformedMessages() {
        refused("bad_request", null);
        refused("bad_request", "");
        refused("bad_request", "not json");
        refused("bad_version", "{\"v\":2,\"id\":\"a\",\"op\":\"list\"}");
        refused("bad_version", "{\"v\":\"1\",\"id\":\"a\",\"op\":\"list\"}");
        refused("bad_version", "{\"v\":1.5,\"id\":\"a\",\"op\":\"list\"}");
        refused("bad_request", "{\"v\":1,\"op\":\"list\"}");
        refused("bad_request", "{\"v\":1,\"id\":\"a b\",\"op\":\"list\"}");
        refused("bad_request", "{\"v\":1,\"id\":\"" + "x".repeat(65) + "\",\"op\":\"list\"}");
        refused("bad_request", "{\"v\":1,\"id\":\"a\",\"op\":\"list\",\"extra\":1}");
        refused("bad_op", "{\"v\":1,\"id\":\"a\",\"op\":\"open_drawer\"}");
        refused("bad_op", "{\"v\":1,\"id\":\"a\"}");
        refused("bad_address", print("a", "00:11:22:aa:bb:cc", B64));
        refused("bad_address", print("a", "00:11:22:AA:BB", B64));
        refused("bad_address", print("a", "../../etc", B64));
        refused("invalid_job", print("a", "00:11:22:AA:BB:CC", "%%%"));
        refused("invalid_job", print("a", "00:11:22:AA:BB:CC", Base64.getEncoder().encodeToString("hello printer".getBytes())));
        refused("bad_request", print("a", "00:11:22:AA:BB:CC", B64).replace("}", ",\"copies\":2}"));
        refused("bad_request", "x".repeat(BridgeRequest.MAX_MESSAGE_CHARS + 1));
    }

    @Test
    public void largestEncoderJobFitsTheMessageLimit() {
        byte[] big = RasterJobTest.job(72, RasterJob.MAX_HEIGHT, 255, true);
        String msg = print("big", "00:11:22:AA:BB:CC", Base64.getEncoder().encodeToString(big));
        assertEquals(big.length, BridgeRequest.parse(msg).job.length);
    }

    @Test
    public void idIsRecoveredOnlyWhenWellFormed() {
        assertEquals("abc", BridgeRequest.idOf("{\"id\":\"abc\"}"));
        assertNull(BridgeRequest.idOf("{\"id\":\"a b\"}"));
        assertNull(BridgeRequest.idOf("{\"id\":7}"));
        assertNull(BridgeRequest.idOf("nope"));
        assertNull(BridgeRequest.idOf(null));
    }
}
