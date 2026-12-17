package com.freshfriesz.ff360.cashier;

import java.util.Base64;
import java.util.Iterator;
import java.util.regex.Pattern;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * One message from the page to the native printer bridge (protocol version 1).
 * {"v":1,"id":"…","op":"list"} or {"v":1,"id":"…","op":"print","address":"AA:BB:CC:DD:EE:FF","job":"<base64>"}.
 * Unknown fields, other versions and malformed values are refused.
 */
public final class BridgeRequest {
    public static final int MAX_MESSAGE_CHARS = 4 * ((RasterJob.MAX_BYTES + 2) / 3) + 512;
    private static final Pattern ID = Pattern.compile("[A-Za-z0-9_-]{1,64}");
    private static final Pattern ADDRESS = Pattern.compile("[0-9A-F]{2}(:[0-9A-F]{2}){5}");

    public final String id;
    public final String op;
    public final String address;
    public final byte[] job;

    private BridgeRequest(String id, String op, String address, byte[] job) {
        this.id = id;
        this.op = op;
        this.address = address;
        this.job = job;
    }

    /** Parse and validate. Throws IllegalArgumentException with a short reason; never echoes the input. */
    public static BridgeRequest parse(String message) {
        if (message == null || message.isEmpty() || message.length() > MAX_MESSAGE_CHARS) throw new IllegalArgumentException("bad_request");
        JSONObject o;
        try {
            o = new JSONObject(message);
        } catch (JSONException e) {
            throw new IllegalArgumentException("bad_request");
        }
        if (o.optInt("v", -1) != 1 || !(o.opt("v") instanceof Integer)) throw new IllegalArgumentException("bad_version");
        String id = string(o, "id");
        if (id == null || !ID.matcher(id).matches()) throw new IllegalArgumentException("bad_request");
        String op = string(o, "op");
        if ("list".equals(op)) {
            onlyKeys(o, "v", "id", "op");
            return new BridgeRequest(id, op, null, null);
        }
        if ("print".equals(op)) {
            onlyKeys(o, "v", "id", "op", "address", "job");
            String address = string(o, "address");
            if (address == null || !ADDRESS.matcher(address).matches()) throw new IllegalArgumentException("bad_address");
            String encoded = string(o, "job");
            if (encoded == null) throw new IllegalArgumentException("invalid_job");
            byte[] job;
            try {
                job = Base64.getDecoder().decode(encoded);
            } catch (IllegalArgumentException e) {
                throw new IllegalArgumentException("invalid_job");
            }
            try {
                RasterJob.check(job);
            } catch (IllegalArgumentException e) {
                throw new IllegalArgumentException("invalid_job");
            }
            return new BridgeRequest(id, op, address, job);
        }
        throw new IllegalArgumentException("bad_op");
    }

    /** The id of a message, if it has a well-formed one, so a refusal can still be correlated. */
    public static String idOf(String message) {
        try {
            if (message == null || message.length() > MAX_MESSAGE_CHARS) return null;
            String id = string(new JSONObject(message), "id");
            return id != null && ID.matcher(id).matches() ? id : null;
        } catch (JSONException e) {
            return null;
        }
    }

    private static String string(JSONObject o, String key) {
        Object v = o.opt(key);
        return v instanceof String ? (String) v : null;
    }

    private static void onlyKeys(JSONObject o, String... allowed) {
        for (Iterator<String> it = o.keys(); it.hasNext(); ) {
            String k = it.next();
            boolean ok = false;
            for (String a : allowed) ok |= a.equals(k);
            if (!ok) throw new IllegalArgumentException("bad_request");
        }
    }
}
