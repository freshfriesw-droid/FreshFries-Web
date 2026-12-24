package com.freshfriesz.ff360.cashier;

import java.util.Base64;
import java.util.Iterator;
import java.util.Map;
import java.util.regex.Pattern;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * One finished report the page hands over to be saved: {"v":1,"name":"report.csv","data":"<base64>"}.
 * Only the report types the web app makes are accepted. The user picks the place in Android's own save screen.
 */
public final class PageFile {
    public static final int MAX_BYTES = 16 * 1024 * 1024;
    static final int MAX_MESSAGE_CHARS = 4 * ((MAX_BYTES + 2) / 3) + 1024;
    private static final Map<String, String> TYPES = Map.of(
        "csv", "text/csv",
        "json", "application/json",
        "pdf", "application/pdf",
        "xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet");
    private static final Pattern UNSAFE = Pattern.compile("[\\p{C}\\\\/:*?\"<>|]");

    public final String name;
    public final String type;
    public final byte[] data;

    private PageFile(String name, String type, byte[] data) {
        this.name = name;
        this.type = type;
        this.data = data;
    }

    /** Parse and validate. Throws IllegalArgumentException; never echoes the input. */
    public static PageFile parse(String message) {
        if (message == null || message.length() > MAX_MESSAGE_CHARS) throw new IllegalArgumentException("bad_request");
        JSONObject o;
        try {
            o = new JSONObject(message);
        } catch (JSONException e) {
            throw new IllegalArgumentException("bad_request");
        }
        for (Iterator<String> it = o.keys(); it.hasNext(); ) {
            String k = it.next();
            if (!"v".equals(k) && !"name".equals(k) && !"data".equals(k)) throw new IllegalArgumentException("bad_request");
        }
        if (!Integer.valueOf(1).equals(o.opt("v"))) throw new IllegalArgumentException("bad_version");
        if (!(o.opt("name") instanceof String) || !(o.opt("data") instanceof String)) throw new IllegalArgumentException("bad_request");
        String name = UNSAFE.matcher((String) o.opt("name")).replaceAll("_");
        int dot = name.lastIndexOf('.');
        String type = dot < 1 || name.length() > 120 ? null : TYPES.get(name.substring(dot + 1));
        if (type == null) throw new IllegalArgumentException("bad_name");
        byte[] data;
        try {
            data = Base64.getDecoder().decode((String) o.opt("data"));
        } catch (IllegalArgumentException e) {
            throw new IllegalArgumentException("bad_data");
        }
        if (data.length == 0 || data.length > MAX_BYTES) throw new IllegalArgumentException("bad_data");
        return new PageFile(name, type, data);
    }
}
