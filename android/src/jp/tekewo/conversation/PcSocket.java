package jp.tekewo.conversation;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import org.json.JSONObject;

/** One native WebSocket. The Tailscale tunnel encrypts the transport; the paired host proves its identity. */
final class PcSocket implements AutoCloseable {
    private static final int MAX_COMMAND = 6 * 65536 + 1024;
    private static final int MAX_RESPONSE = 32 * 1024 * 1024;
    private static final String WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
    private static final SecureRandom RANDOM = new SecureRandom();
    private final Socket socket;
    private DataInputStream input;
    private DataOutputStream output;

    PcSocket(Socket socket, PcEndpoint endpoint) throws Exception {
        this.socket = socket;
        try {
            socket.connect(new InetSocketAddress(InetAddress.getByName(endpoint.address()), endpoint.port()), 3500);
            socket.setTcpNoDelay(true);
            socket.setSoTimeout(7000);
            input = new DataInputStream(new BufferedInputStream(socket.getInputStream()));
            output = new DataOutputStream(socket.getOutputStream());
            handshake(endpoint);
            socket.setSoTimeout(15000);
        } catch (Exception error) {
            close();
            if (error instanceof IOException && error.getMessage() != null && error.getMessage().startsWith("PC ")) throw error;
            throw new IOException("PC に接続できません。Conversation ホストと Tailscale の接続を確認してください。");
        }
    }

    private void handshake(PcEndpoint endpoint) throws Exception {
        byte[] random = new byte[32];
        RANDOM.nextBytes(random);
        ByteBuffer.wrap(random).putLong(System.currentTimeMillis() / 1000);
        String nonce = hex(random);
        RANDOM.nextBytes(random);
        String key = Base64.getEncoder().encodeToString(java.util.Arrays.copyOf(random, 16));
        String header = "GET /v1 HTTP/1.1\r\nHost: " + endpoint.host()
                + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: " + key
                + "\r\nAuthorization: Conversation " + nonce + ":" + proof(endpoint, "client", nonce) + "\r\n\r\n";
        output.write(header.getBytes(StandardCharsets.US_ASCII));
        output.flush();
        ByteArrayOutputStream response = new ByteArrayOutputStream();
        int suffix = 0;
        while (response.size() < 4096) {
            int byteValue = input.readUnsignedByte();
            response.write(byteValue);
            suffix = (suffix << 8) | byteValue;
            if (suffix == 0x0d0a0d0a) break;
        }
        if (suffix != 0x0d0a0d0a) throw invalidHost();
        String[] lines = response.toString("US-ASCII").split("\r\n");
        if (lines.length < 4 || !lines[0].startsWith("HTTP/1.1 101 ")) throw invalidHost();
        Map<String, String> headers = new HashMap<>();
        for (int i = 1; i < lines.length; i++) {
            int colon = lines[i].indexOf(':');
            if (colon <= 0 || headers.put(lines[i].substring(0, colon).toLowerCase(Locale.ROOT), lines[i].substring(colon + 1).trim()) != null)
                throw invalidHost();
        }
        String accept = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-1")
                .digest((key + WS_GUID).getBytes(StandardCharsets.US_ASCII)));
        String hostProof = headers.getOrDefault("x-conversation-proof", "");
        if (!"websocket".equalsIgnoreCase(headers.get("upgrade"))
                || !"upgrade".equalsIgnoreCase(headers.get("connection"))
                || !accept.equals(headers.get("sec-websocket-accept"))
                || headers.containsKey("sec-websocket-extensions") || headers.containsKey("sec-websocket-protocol")
                || !MessageDigest.isEqual(proof(endpoint, "server", nonce).getBytes(StandardCharsets.US_ASCII),
                    hostProof.getBytes(StandardCharsets.US_ASCII))) throw invalidHost();
    }

    private static IOException invalidHost() { return new IOException("PC を認証できません。端末接続用トークンとホストのバージョンを確認してください。"); }

    private static String proof(PcEndpoint endpoint, String role, String nonce) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(endpoint.token().getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
        return hex(mac.doFinal(("Conversation.pc.v1\n" + role + "\n" + nonce + "\n" + endpoint.host()).getBytes(StandardCharsets.UTF_8)));
    }

    static String hex(byte[] bytes) {
        char[] result = new char[bytes.length * 2];
        for (int i = 0; i < bytes.length; i++) {
            int value = bytes[i] & 255;
            result[2 * i] = Character.forDigit(value >>> 4, 16);
            result[2 * i + 1] = Character.forDigit(value & 15, 16);
        }
        return new String(result);
    }

    void send(JSONObject command) throws IOException {
        byte[] data = command.toString().getBytes(StandardCharsets.UTF_8);
        if (data.length > MAX_COMMAND) throw new IOException("PC に送るデータが大きすぎます。");
        writeFrame(1, data);
    }

    void streaming() throws IOException { socket.setSoTimeout(300_000); }

    JSONObject receive() throws Exception {
        ByteArrayOutputStream body = new ByteArrayOutputStream();
        boolean continuing = false;
        for (int frame = 0; frame < 128; frame++) {
            int first = input.readUnsignedByte(), second = input.readUnsignedByte();
            boolean last = (first & 128) != 0;
            int opcode = first & 15;
            boolean control = opcode >= 8;
            int lengthCode = second & 127;
            if ((first & 0x70) != 0 || (second & 128) != 0 || (control && (!last || opcode > 10 || lengthCode > 125))
                    || (!control && opcode != (continuing ? 0 : 1))) break;
            long length = lengthCode <= 125 ? lengthCode : lengthCode == 126 ? input.readUnsignedShort() : input.readLong();
            if (length < 0 || length > MAX_RESPONSE - body.size() || (lengthCode == 126 && length < 126)
                    || (lengthCode == 127 && length < 65536)) break;
            byte[] payload = new byte[(int)length];
            input.readFully(payload);
            if (opcode == 8) throw new IOException("PC との接続が切れました。");
            if (opcode == 9) { writeFrame(10, payload); continue; }
            if (opcode == 10) continue;
            if (last && !continuing) return decode(payload);
            body.write(payload);
            if (last) return decode(body.toByteArray());
            continuing = true;
        }
        throw new IOException("PC からの応答形式が不正です。");
    }

    private static JSONObject decode(byte[] bytes) throws Exception {
        String text = StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(bytes)).toString();
        return new JSONObject(text);
    }

    private void writeFrame(int opcode, byte[] body) throws IOException {
        output.writeByte(0x80 | opcode);
        if (body.length <= 125) output.writeByte(0x80 | body.length);
        else if (body.length <= 65535) { output.writeByte(0x80 | 126); output.writeShort(body.length); }
        else { output.writeByte(0x80 | 127); output.writeLong(body.length); }
        byte[] mask = new byte[4];
        RANDOM.nextBytes(mask);
        output.write(mask);
        for (int i = 0; i < body.length; i++) body[i] ^= mask[i & 3];
        output.write(body);
        output.flush();
    }

    @Override public void close() { try { socket.close(); } catch (IOException ignored) {} }
}
