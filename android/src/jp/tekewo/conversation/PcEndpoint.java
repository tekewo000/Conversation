package jp.tekewo.conversation;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import java.io.IOException;
import org.json.JSONObject;

record PcEndpoint(String address, int port, String token) {
    static PcEndpoint parse(String value, String token) throws IOException {
        String[] host = value.trim().split(":", -1);
        String[] parts = host[0].split("\\.", -1);
        if (host.length > 2 || parts.length != 4 || !parts[0].equals("100")) throw addressError();
        int[] octets = new int[4];
        for (int i = 0; i < parts.length; i++) {
            if (!parts[i].matches("0|[1-9][0-9]{0,2}")) throw addressError();
            octets[i] = Integer.parseInt(parts[i]);
            if (octets[i] > 255) throw addressError();
        }
        if (octets[1] < 64 || octets[1] > 127) throw addressError();
        int port = 48650;
        if (host.length == 2) {
            if (!host[1].matches("[1-9][0-9]{0,4}")) throw addressError();
            port = Integer.parseInt(host[1]);
            if (port > 65535) throw addressError();
        }
        return new PcEndpoint(host[0], port, token(token));
    }

    static PcEndpoint debugLoopback(Context context, int port, String token) throws IOException {
        if ((context.getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0 || port < 1 || port > 65535)
            throw addressError();
        return new PcEndpoint("127.0.0.1", port, token(token));
    }

    String host() { return address + ":" + port; }

    @Override public String toString() { return host(); }

    static PcEndpoint load(Context context) throws Exception {
        JSONObject stored = new ConnectionStore(context, "pc-host").load();
        String host = stored.optString("host");
        if (host.matches("127\\.0\\.0\\.1:[1-9][0-9]{0,4}"))
            return debugLoopback(context, Integer.parseInt(host.substring("127.0.0.1:".length())), stored.getString("token"));
        return host.isEmpty() ? null : parse(host, stored.getString("token"));
    }

    void save(Context context) throws Exception {
        new ConnectionStore(context, "pc-host").save(new JSONObject().put("host", host()).put("token", token));
    }

    private static String token(String input) throws IOException {
        String value = input.trim();
        if (!value.matches("[A-Za-z0-9_\\-]{32,256}")) throw new IOException("PC が発行した端末接続用トークンを入力してください。");
        return value;
    }

    private static IOException addressError() { return new IOException("PC の Tailscale IPv4 アドレスとポートを確認してください。"); }
}
