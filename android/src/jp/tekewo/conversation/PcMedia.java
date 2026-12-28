package jp.tekewo.conversation;

import android.content.Context;
import android.util.AtomicFile;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.Arrays;

/** Remote media is addressed by the original content digest and cached only as ciphertext. */
final class PcMedia {
    static volatile Context application;

    static boolean remote(File person) {
        if (application == null) return false;
        PcHandoff.Ownership owner = new PcHandoff(application).get(person.getName());
        return owner != null && owner.active();
    }

    static byte[] read(File person, AttachmentFiles.Ref ref) throws Exception {
        File original = new File(person, "media/" + ref.fileName);
        if (original.isFile()) {
            DataFiles.path(person, original);
            try { return decode(person, ref, readBytes(original)); }
            catch (IOException damaged) { /* The PC can supply a verified copy. */ }
        }
        AtomicFile cache = cache(person, ref);
        if (cache.getBaseFile().isFile()) try (InputStream input = cache.openRead()) {
            return decode(person, ref, AttachmentMedia.bounded(input, AttachmentFiles.MAX_BYTES + DataVault.OVERHEAD));
        } catch (IOException damaged) { cache.delete(); }
        PcEndpoint endpoint = PcEndpoint.load(application);
        if (endpoint == null) throw new IOException("PC に接続してください。");
        try (PcClient client = new PcClient(endpoint)) {
            byte[] encoded = client.download(person.getName(), "media/" + ref.fileName);
            byte[] plaintext = decode(person, ref, encoded);
            save(cache, encoded);
            return plaintext;
        }
    }

    static AttachmentFiles.Ref upload(PcClient client, File person, String name, String extension, InputStream source) throws Exception {
        byte[] bytes = AttachmentMedia.bounded(source, AttachmentFiles.MAX_BYTES);
        if (bytes.length == 0) throw new IOException("空のファイルは添付できません。");
        String fileName = GitArchiveFiles.sha256(bytes) + "." + extension;
        AttachmentFiles.Ref ref = new AttachmentFiles.Ref(AttachmentFiles.label(name), fileName);
        byte[] key = ImageVault.keys.get(person, false);
        try {
            byte[] encoded = ref.image() ? ImageVault.seal(key, person.getName(), fileName, bytes)
                    : DataVault.seal(key, person.getName(), "file", "media/" + fileName, bytes);
            client.upload(person.getName(), "media/" + fileName, encoded);
            save(cache(person, ref), encoded);
            return ref;
        } finally { Arrays.fill(key, (byte)0); Arrays.fill(bytes, (byte)0); }
    }

    private static byte[] readBytes(File file) throws IOException {
        try (InputStream input = Files.newInputStream(file.toPath())) {
            return AttachmentMedia.bounded(input, AttachmentFiles.MAX_BYTES + DataVault.OVERHEAD);
        }
    }

    private static byte[] decode(File person, AttachmentFiles.Ref ref, byte[] encoded) throws Exception {
        byte[] key = ImageVault.keys.get(person, false);
        try {
            byte[] bytes = ref.image() ? ImageVault.open(key, person.getName(), ref.fileName, encoded)
                    : DataVault.open(key, person.getName(), "file", "media/" + ref.fileName, encoded);
            String digest = PcSocket.hex(MessageDigest.getInstance("SHA-256").digest(bytes));
            if (!ref.fileName.startsWith(digest + ".")) {
                Arrays.fill(bytes, (byte)0);
                throw new IOException("PC の添付ファイルを照合できませんでした。");
            }
            return bytes;
        } finally { Arrays.fill(key, (byte)0); }
    }

    private static AtomicFile cache(File person, AttachmentFiles.Ref ref) throws IOException {
        if (application == null || !ref.fileName.matches("[0-9a-f]{64}\\.(jpg|png|webp|gif|mp4|webm|mov|pdf|txt)"))
            throw new IOException("添付ファイルの参照が不正です。");
        File directory = new File(application.getCacheDir(), "pc-media/" + person.getName());
        if (!directory.isDirectory() && !directory.mkdirs() && !directory.isDirectory()) throw new IOException("添付の一時保存先を開けません。");
        return new AtomicFile(new File(directory, ref.fileName));
    }

    private static void save(AtomicFile file, byte[] bytes) throws IOException {
        FileOutputStream output = file.startWrite();
        try { output.write(bytes); file.finishWrite(output); }
        catch (IOException error) { file.failWrite(output); throw error; }
    }
}
