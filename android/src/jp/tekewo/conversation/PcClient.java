package jp.tekewo.conversation;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.Socket;
import java.util.Base64;
import java.util.HashSet;
import java.util.Set;
import org.json.JSONArray;
import org.json.JSONObject;

final class PcClient implements AutoCloseable {
    static final int CHUNK_BYTES = 128 * 1024;
    final PcEndpoint endpoint;
    private final Set<Socket> sockets = new HashSet<>();
    private boolean closed;

    PcClient(PcEndpoint endpoint) { this.endpoint = endpoint; }

    final class Connection implements AutoCloseable {
        private final Socket socket;
        private final PcSocket wire;

        Connection() throws Exception {
            socket = new Socket();
            synchronized (sockets) {
                if (closed) throw new IOException("PC 接続を終了しました。");
                sockets.add(socket);
            }
            try { wire = new PcSocket(socket, endpoint); }
            catch (Exception error) {
                synchronized (sockets) { sockets.remove(socket); }
                throw error;
            }
        }

        JSONObject call(JSONObject command) throws Exception {
            wire.send(command);
            return checked(wire.receive());
        }

        JSONObject call(String person, String op) throws Exception { return call(command(person, op)); }

        JSONObject history(String person, int first) throws Exception {
            JSONObject page = call(command(person, "history").put("after", first));
            JSONArray messages = page.getJSONArray("messages");
            int through = page.getInt("through"), total = page.getInt("total");
            if (messages.length() > 80 || through < messages.length() || through > total
                    || (first >= 0 && through - messages.length() != first)) throw new IOException("PC の会話履歴の範囲が不正です。");
            page.put("first", through - messages.length());
            for (int i = 0; i < messages.length(); i++) {
                JSONObject message = messages.getJSONObject(i);
                message.put("text", message.getString("content"));
                message.remove("content");
            }
            return page;
        }

        void longRequest() throws IOException { wire.streaming(); }

        JSONObject stream(JSONObject command, java.util.function.Consumer<JSONObject> listener) throws Exception {
            wire.streaming();
            wire.send(command);
            for (;;) {
                JSONObject frame = wire.receive();
                switch (frame.getString("event")) {
                    case "saved", "delta" -> listener.accept(frame);
                    case "done", "resync", "retry_required", "error" -> { return frame; }
                    default -> throw new IOException("PC からの返信形式が不正です。");
                }
            }
        }

        @Override public void close() {
            wire.close();
            synchronized (sockets) { sockets.remove(socket); }
        }
    }

    JSONObject call(String person, String op) throws Exception { return call(command(person, op)); }

    JSONObject call(JSONObject command) throws Exception {
        try (Connection connection = new Connection()) { return connection.call(command); }
    }

    PcSettings settings() throws Exception { return settings(false); }

    PcSettings settings(boolean refreshModels) throws Exception {
        JSONObject command = new JSONObject().put("op", "settings_get");
        if (refreshModels) command.put("refresh_models", true);
        return PcSettings.read(call(command));
    }

    PcSettings saveSettings(PcSettings settings) throws Exception {
        return PcSettings.read(call(settings.saveCommand()));
    }

    JSONObject turn(String person, String op, int after, String text, java.util.function.Consumer<JSONObject> listener) throws Exception {
        try (Connection connection = new Connection()) {
            return connection.stream(command(person, op).put("after", after).put("text", text), listener);
        }
    }

    JSONObject history(String person, int first) throws Exception {
        try (Connection connection = new Connection()) { return connection.history(person, first); }
    }

    byte[] download(String person, String file) throws Exception {
        int size = -1;
        ByteArrayOutputStream result = new ByteArrayOutputStream();
        try (Connection connection = new Connection()) {
            for (int offset = 0;;) {
                JSONObject response = connection.call(command(person, "asset_get").put("file", file).put("offset", offset));
                int announced = response.getInt("size");
                int next = response.getInt("next");
                byte[] bytes = Base64.getDecoder().decode(response.getString("data"));
                if (!file.equals(response.getString("file")) || offset != response.getInt("offset")
                        || announced <= 0 || announced > AttachmentFiles.MAX_BYTES + DataVault.OVERHEAD
                        || (size >= 0 && size != announced) || next > announced
                        || bytes.length == 0 || bytes.length > CHUNK_BYTES || next != offset + bytes.length
                        || response.getBoolean("done") != (next == announced)) throw new IOException("PC の添付ファイルの範囲が不正です。");
                size = announced;
                result.write(bytes);
                if (next == size) return result.toByteArray();
                offset = next;
            }
        }
    }

    void upload(String person, String file, byte[] contents) throws Exception {
        String sha = GitArchiveFiles.sha256(contents);
        try (Connection connection = new Connection()) {
            for (int offset = 0; offset < contents.length;) {
                int end = Math.min(contents.length, offset + CHUNK_BYTES);
                JSONObject result = connection.call(command(person, "asset_put").put("file", file).put("offset", offset)
                        .put("size", contents.length).put("sha256", sha)
                        .put("data", Base64.getEncoder().encodeToString(java.util.Arrays.copyOfRange(contents, offset, end))));
                if (!file.equals(result.getString("file")) || result.getInt("offset") < end
                        || result.getInt("offset") > contents.length || result.getBoolean("done") != (result.getInt("offset") == contents.length))
                    throw new IOException("PC の添付ファイルの保存位置が不正です。");
                offset = result.getInt("offset");
            }
        }
    }

    static JSONObject command(String person, String op) throws Exception { return new JSONObject().put("op", op).put("person_id", person); }

    private static JSONObject checked(JSONObject response) throws IOException {
        if (response.optString("event").equals("error")) {
            if (response.optString("code").equals("settings_conflict")) throw new SettingsConflict();
            String detail = response.optString("text");
            throw new IOException(detail.isEmpty() ? "PC で処理できませんでした。" : detail);
        }
        return response;
    }

    static final class SettingsConflict extends IOException {}

    @Override public void close() {
        synchronized (sockets) {
            closed = true;
            for (Socket socket : sockets) try { socket.close(); } catch (IOException ignored) {}
            sockets.clear();
        }
    }
}
