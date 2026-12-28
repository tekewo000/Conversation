package jp.tekewo.conversation;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.ByteArrayInputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;
import java.util.function.Consumer;
import org.json.JSONArray;
import org.json.JSONObject;

/** The phone remains read-only from the first upload until ownership is confirmed by the PC. */
final class PcHandoff {
    private static final String ACTIVE = "active";
    private static final String PENDING = "pending";
    private static final Set<String> ROOT_FILES = Set.of("person.md", "profile.md", "person.json", "display-name.json",
            "state.json", ".git-sync.json", "icon.png");
    private static final Set<String> FOLDERS = Set.of("media", "export", ".interrupted-writes");
    private static final Set<String> GENERATED = Set.of("conversation.sqlite3", ".semantic-cache.sqlite3",
            ".data-key-v1", ".data-migrated-v1", ".data-recovery-exported");

    record Ownership(String phase, String migrationId, String host) {
        boolean active() { return phase.equals(ACTIVE); }
    }
    record Entry(String path, long size, String sha256, File file, byte[] payload, long cursor) {}

    interface Archive {
        String delta(long cursor) throws Exception;
        int messageCount() throws Exception;
    }

    private final SharedPreferences ownership;

    PcHandoff(Context context) { ownership = context.getSharedPreferences("conversation-pc-ownership", Context.MODE_PRIVATE); }

    static boolean fenced(Context context, String id) { return new PcHandoff(context).ownership.contains(id); }

    Ownership get(String id) {
        String[] fields = ownership.getString(id, "").split("\\|", -1);
        return fields.length == 3 ? new Ownership(fields[0], fields[1], fields[2]) : null;
    }

    boolean hasOwnerOnAnotherHost(String host) {
        for (String person : ownership.getAll().keySet()) {
            Ownership state = get(person);
            if (state == null || !state.host.equals(host)) return true;
        }
        return false;
    }

    Ownership freeze(String id, PcEndpoint endpoint) throws IOException {
        Ownership state = get(id);
        if (state == null) {
            if (ownership.contains(id)) throw new IOException("引き継ぎの状態を読み込めませんでした。");
            state = new Ownership(PENDING, UUID.randomUUID().toString(), endpoint.host());
            store(id, state);
        }
        if (!state.host.equals(endpoint.host())) throw new IOException("引き継ぎを開始した PC に接続してください。");
        return state;
    }

    private void store(String person, Ownership state) throws IOException {
        if (!ownership.edit().putString(person, state.phase + "|" + state.migrationId + "|" + state.host).commit())
            throw new IOException("引き継ぎの状態を端末に保存できませんでした。");
    }

    void transfer(PcClient pc, PersonRegistry.Person person, Ownership fence, Archive archive, Consumer<String> progress) throws Exception {
        JSONObject remote = pc.call(person.id, "profile_status");
        String state = remote.getString("state");
        if (!state.equals("missing") && !fence.migrationId.equals(remote.optString("migration_id")))
            throw new IOException("PC に別の引き継ぎが存在します。データは上書きされませんでした。");
        byte[] key = ImageVault.keys.get(person.directory, false);
        try {
            Snapshot source = snapshot(person, key, archive);
            if (!state.equals(ACTIVE)) {
                try (PcClient.Connection connection = pc.new Connection()) {
                    if (!state.equals("prepared")) {
                        JSONObject begin = connection.call(command(person.id, fence, "migration_begin")
                                .put("sha256", GitArchiveFiles.sha256(source.manifest)));
                        requireIdentity(begin, person.id, fence);
                        if (!begin.optString("state").equals("uploading")) throw new IOException("PC が引き継ぎを開始できませんでした。");
                        upload(connection, person.id, fence, new Entry("manifest.json", source.manifest.length, "", null, source.manifest, -1), archive);
                        int index = 0;
                        for (Entry entry : source.entries) {
                            progress.accept("データを転送しています（" + ++index + " / " + source.entries.size() + "）");
                            upload(connection, person.id, fence, entry, archive);
                        }
                    }
                    progress.accept("PC で保存内容を照合しています");
                    connection.longRequest();
                    JSONObject prepared = connection.call(command(person.id, fence, "migration_prepare"));
                    verify(prepared, person.id, fence, source, "prepared");
                    // A lost reply to commit leaves the phone fenced. Resuming confirms the same PC archive.
                    remote = connection.call(command(person.id, fence, "migration_commit"));
                }
            }
            verify(remote, person.id, fence, source, ACTIVE);
            store(person.id, new Ownership(ACTIVE, fence.migrationId, fence.host));
        } finally { Arrays.fill(key, (byte)0); }
    }

    void cancel(PcClient pc, String person) throws Exception {
        Ownership fence = get(person);
        if (fence == null || fence.active() || !fence.host.equals(pc.endpoint.host()))
            throw new IOException("中止できる引き継ぎを確認できませんでした。");
        JSONObject status = pc.call(command(person, fence, "migration_abort"));
        if (!person.equals(status.optString("person_id")) || !"missing".equals(status.optString("state")))
            throw new IOException("PC で引き継ぎを中止できませんでした。");
        if (!ownership.edit().remove(person).commit()) throw new IOException("引き継ぎの中止を端末に保存できませんでした。");
    }

    private record Snapshot(byte[] manifest, List<Entry> entries, long cursor, int messages) {}

    private static Snapshot snapshot(PersonRegistry.Person person, byte[] key, Archive archive) throws Exception {
        if (key.length != 32) throw new IOException("引き継ぎ用のデータ鍵が不正です。");
        int messages = archive.messageCount();
        ArrayList<Entry> entries = new ArrayList<>();
        add(entries, "meta.json", encode(new JSONObject().put("display_name", person.displayName)
                .put("repository", person.repository == null ? "" : person.repository).put("repository_id", person.remoteId).toString()));
        add(entries, "data-key.bin", key);
        long cursor = 0;
        for (;;) {
            byte[] payload = encode(archive.delta(cursor));
            JSONObject delta = new JSONObject(new String(payload, StandardCharsets.UTF_8));
            long through = delta.getLong("through_cursor");
            if (delta.getInt("format") != 1 || delta.getLong("from_cursor") != cursor || through < cursor
                    || !person.id.equals(delta.getJSONObject("person").getString("id"))
                    || (delta.getBoolean("has_more") && through == cursor)) throw new IOException("会話の差分を検証できませんでした。");
            String path = String.format(Locale.ROOT, "archive/%016d.json", cursor);
            entries.add(new Entry(path, payload.length, GitArchiveFiles.sha256(payload), null, null, cursor));
            cursor = through;
            if (!delta.getBoolean("has_more")) break;
        }
        Path root = person.directory.toPath();
        try (java.util.stream.Stream<Path> paths = Files.walk(root)) {
            for (Path file : (Iterable<Path>)paths.sorted(Comparator.comparing(Path::toString))::iterator) {
                if (Files.isSymbolicLink(file)) throw new IOException("引き継ぎ元にリンクが見つかりました。");
                if (!Files.isRegularFile(file)) continue;
                String path = DataFiles.path(person.directory, file.toFile());
                if (GENERATED.contains(path) || transientDatabaseFile(path)) continue;
                String prefix = path.contains("/") ? path.substring(0, path.indexOf('/')) : "";
                if (!ROOT_FILES.contains(path) && !FOLDERS.contains(prefix))
                    throw new IOException("引き継ぎの対象を確認できない端末データがあります。" + path);
                long size = Files.size(file);
                if (size <= 0) throw new IOException("空の保存ファイルが見つかりました。" + path);
                MessageDigest sha = MessageDigest.getInstance("SHA-256");
                try (InputStream input = Files.newInputStream(file)) {
                    byte[] chunk = new byte[PcClient.CHUNK_BYTES];
                    for (int read; (read = input.read(chunk)) != -1;) sha.update(chunk, 0, read);
                }
                entries.add(new Entry(path, size, PcSocket.hex(sha.digest()), file.toFile(), null, -1));
            }
        }
        JSONArray files = new JSONArray();
        for (Entry entry : entries) files.put(new JSONObject().put("path", entry.path).put("size", entry.size).put("sha256", entry.sha256));
        byte[] manifest = encode(new JSONObject().put("format", 1).put("person_id", person.id).put("cursor", cursor)
                .put("message_count", messages).put("files", files).toString());
        return new Snapshot(manifest, entries, cursor, messages);
    }

    private static boolean transientDatabaseFile(String name) {
        return name.matches("(?:conversation|\\.semantic-cache)\\.sqlite3-(?:wal|shm|journal)");
    }

    private static void add(List<Entry> entries, String path, byte[] bytes) throws Exception {
        entries.add(new Entry(path, bytes.length, GitArchiveFiles.sha256(bytes), null, bytes, -1));
    }

    private static void upload(PcClient.Connection connection, String person, Ownership fence, Entry entry, Archive archive) throws Exception {
        byte[] memory = entry.cursor >= 0 ? encode(archive.delta(entry.cursor)) : entry.payload;
        if (entry.cursor >= 0 && (memory.length != entry.size || !GitArchiveFiles.sha256(memory).equals(entry.sha256)))
            throw new IOException("引き継ぎ中に端末の保存内容が変わりました。");
        try (InputStream input = entry.file == null ? new ByteArrayInputStream(memory) : Files.newInputStream(entry.file.toPath())) {
            PcHandoff.uploadStream(connection, person, fence, entry, input);
        }
    }

    private static void uploadStream(PcClient.Connection connection, String person, Ownership fence, Entry entry, InputStream input) throws Exception {
        byte[] buffer = new byte[PcClient.CHUNK_BYTES];
        for (long offset = 0; offset < entry.size;) {
            int wanted = (int)Math.min(buffer.length, entry.size - offset);
            int read = 0;
            while (read < wanted) {
                int count = input.read(buffer, read, wanted - read);
                if (count < 0) throw new IOException("引き継ぎ中に転送するファイルが変わりました。");
                read += count;
            }
            byte[] encoded = read == buffer.length ? buffer : Arrays.copyOf(buffer, read);
            JSONObject reply = connection.call(command(person, fence, "migration_chunk").put("file", entry.path)
                    .put("offset", offset).put("size", entry.size).put("data", Base64.getEncoder().encodeToString(encoded)));
            requireIdentity(reply, person, fence);
            long stored = reply.getLong("offset");
            if (!entry.path.equals(reply.getString("file")) || stored < offset + read || stored > entry.size)
                throw new IOException("PC が保存した引き継ぎ位置を確認できませんでした。");
            // Resend acknowledged chunks in order. The PC checks exact bytes during recovery.
            offset += read;
            if (encoded != buffer) Arrays.fill(encoded, (byte)0);
        }
        Arrays.fill(buffer, (byte)0);
    }

    private static JSONObject command(String id, Ownership fence, String op) throws Exception {
        return PcClient.command(id, op).put("migration_id", fence.migrationId);
    }

    private static void requireIdentity(JSONObject status, String id, Ownership fence) throws Exception {
        if (!id.equals(status.getString("person_id")) || !fence.migrationId.equals(status.getString("migration_id")))
            throw new IOException("PC から異なる引き継ぎの情報を受信しました。");
    }

    private static void verify(JSONObject status, String id, Ownership fence, Snapshot source, String phase) throws Exception {
        requireIdentity(status, id, fence);
        if (!phase.equals(status.getString("state")) || status.getLong("cursor") != source.cursor || status.getInt("message_count") != source.messages
                || !GitArchiveFiles.sha256(source.manifest).equals(status.optString("sha256")))
            throw new IOException("PC に保存された会話と端末の会話を照合できませんでした。");
    }

    private static byte[] encode(String value) { return value.getBytes(StandardCharsets.UTF_8); }
}
