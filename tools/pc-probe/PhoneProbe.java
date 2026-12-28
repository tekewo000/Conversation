import java.io.*;
import java.net.Socket;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.Arrays;
import java.util.Locale;
import org.json.JSONObject;
import static java.nio.charset.StandardCharsets.UTF_8;

/** Android-only DEX smoke client. Limited to the probe's small unfragmented frames. */
public final class PhoneProbe {
    private static final SecureRandom random = new SecureRandom();
    private static final String PROMPT = "雨が強い日は外出を控えて家で過ごすのが好きです。";
    private static final String FOLLOW_UP = "土砂降りのときはどうする？";
    private static final String ANSWER = "そうだね。覚えておくよ。";

    private static void expect(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    private static void send(DataOutputStream out, JSONObject request) throws Exception {
        byte[] mask = new byte[4], body = request.toString().getBytes(UTF_8);
        random.nextBytes(mask);
        expect(body.length <= 65535, "test fixture too long");
        out.writeByte(0x81);
        out.writeByte(128 | Math.min(body.length, 126));
        if (body.length >= 126) out.writeShort(body.length);
        out.write(mask);
        for (int i = 0; i < body.length; i++) body[i] ^= mask[i % 4];
        out.write(body);
        out.flush();
    }

    private static String read(DataInputStream in) throws IOException {
        expect(in.readUnsignedByte() == 0x81, "expected text frame");
        int size = in.readUnsignedByte();
        expect(size <= 126, "unexpected probe response size or mask");
        if (size == 126) size = in.readUnsignedShort();
        byte[] data = new byte[size];
        in.readFully(data);
        return new String(data, UTF_8);
    }

    private static void run(int port, String token, String mode, int after) throws Exception {
        try (Socket socket = new Socket("127.0.0.1", port)) {
            socket.setSoTimeout(8000);
            socket.setTcpNoDelay(true);
            DataOutputStream out = new DataOutputStream(socket.getOutputStream());
            DataInputStream in = new DataInputStream(new BufferedInputStream(socket.getInputStream()));
            byte[] nonce = new byte[16];
            random.nextBytes(nonce);
            String key = Base64.getEncoder().encodeToString(nonce);
            String headers = "GET /v1 HTTP/1.1\r\nHost: 127.0.0.1:" + port +
                "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n" +
                "Sec-WebSocket-Key: " + key + "\r\nAuthorization: Bearer " + token + "\r\n\r\n";
            out.write(headers.getBytes(UTF_8));
            out.flush();
            if (mode.equals("reject")) {
                expect(in.read() == -1, "wrong token accepted");
                return;
            }
            StringBuilder response = new StringBuilder();
            while (!response.toString().endsWith("\r\n\r\n")) {
                expect(response.length() < 4096, "bad upgrade");
                response.append((char)in.readUnsignedByte());
            }
            String accept = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-1")
                .digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").getBytes(UTF_8)));
            expect(response.toString().startsWith("HTTP/1.1 101 ") &&
                response.toString().contains("Sec-WebSocket-Accept: " + accept + "\r\n"), "upgrade failed");
            String op = mode.equals("history") || mode.equals("recall") ? mode : "send";
            JSONObject req = new JSONObject().put("op", op).put("after", after)
                .put("text", op.equals("recall") || after == 2 ? FOLLOW_UP : PROMPT);
            send(out, req);
            String result = read(in);
            switch (mode) {
                case "history":
                    JSONObject history = new JSONObject(result);
                    expect(history.getInt("total") == 4 && history.getInt("through") == 4
                        && !history.getBoolean("pending") && history.getJSONArray("messages").length() == 4-after, result);
                    for (int i = after; i < 4; i++) {
                        JSONObject row = history.getJSONArray("messages").getJSONObject(i-after);
                        expect(row.getLong("id") == i+1 && row.getString("content").equals(
                            i%2 != 0 ? ANSWER : i == 0 ? PROMPT : FOLLOW_UP), result);
                    }
                    break;
                case "recall":
                    JSONObject snapshot = new JSONObject(result);
                    for (int i = 0; i < 100 && (snapshot.getJSONObject("memory_progress").getInt("processed_messages") != after
                         || snapshot.getJSONArray("memories").length() == 0); i++) {
                        Thread.sleep(100);
                        send(out, req);
                        snapshot = new JSONObject(read(in));
                    }
                    expect(snapshot.getJSONObject("memory_progress").getInt("processed_messages") == after &&
                        snapshot.getJSONArray("memories").getJSONObject(0).getString("key").equals("weather-preference"), result);
                    if (after == 2) break;
                    long[] samples = new long[100];
                    for (int i = -10; i < samples.length; i++) {
                        long start = System.nanoTime();
                        send(out, req);
                        String next = read(in);
                        long elapsed = System.nanoTime() - start;
                        expect(new JSONObject(next).getJSONArray("memories").getJSONObject(0)
                            .getString("key").equals("weather-preference"), "Lost recall result");
                        if (i >= 0) samples[i] = elapsed;
                    }
                    Arrays.sort(samples);
                    System.out.printf(Locale.ROOT, "Warm recall RTT (100 samples) p50 %.3f ms p95 %.3f ms%n",
                        samples[49]/1e6, samples[94]/1e6);
                    break;
                case "retry": expect(new JSONObject(result).getString("event").equals("resync"), result); break;
                case "disconnect": expect(new JSONObject(result).getString("event").equals("saved"), result); return;
                default:
                    expect(new JSONObject(result).getString("event").equals("saved"), result);
                    StringBuilder answer = new StringBuilder();
                    while (true) {
                        JSONObject part = new JSONObject(read(in));
                        if (part.getString("event").equals("done")) break;
                        expect(part.getString("event").equals("delta"), part.toString());
                        answer.append(part.getString("text"));
                    }
                    expect(answer.toString().equals(ANSWER), "Unexpected visible reply");
            }
            byte[] mask = new byte[4];
            random.nextBytes(mask);
            out.writeByte(0x88);
            out.writeByte(0x80);
            out.write(mask);
            out.flush();
            expect(in.readUnsignedByte() == 0x88 && in.readUnsignedByte() == 2 &&
                in.readUnsignedShort() == 1000, "missing normal close");
        }
    }

    public static void main(String[] args) throws Exception {
        int port = Integer.parseInt(args[0]);
        String token = args[1];
        run(port, token + "x", "reject", 0);
        if (args[2].equals("1")) {
            run(port, token, "send", 0);
            run(port, token, "recall", 2);
            run(port, token, "disconnect", 2);
        }
        run(port, token, "recall", 4);
        run(port, token, "retry", 2);
        run(port, token, "history", 2);
        run(port, token, "history", 0);
        System.out.println("PASS Android WebSocket pass " + args[2] + " (auth, retry, delta, history, recall)");
    }
}
