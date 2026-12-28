package jp.tekewo.conversation;

import android.content.Context;
import org.json.JSONArray;
import org.json.JSONObject;

/** A private edit buffer and unresolved send receipt survive process death or a lost connection. */
final class PcDraft {
    record Value(String draft, String attachments, boolean imageMode) {
        static Value read(JSONObject object) { return new Value(object.optString("draft"), object.optString("attachments"), object.optBoolean("image_mode")); }
        JSONObject fields(JSONObject object) throws Exception { return object.put("draft", draft).put("attachments", attachments).put("image_mode", imageMode); }
        String message() { return attachments.isEmpty() ? draft : draft + "\n\n" + attachments; }
    }

    private final ConnectionStore store;
    private final String person;

    PcDraft(Context context, String person) { this.person = person; store = new ConnectionStore(context, "pc-draft-" + person); }

    synchronized JSONObject read() throws Exception { return store.load(); }

    synchronized void save(Value value) throws Exception {
        store.save(value.fields(store.load()).put("dirty", true));
    }

    synchronized void rememberBase(Value value) throws Exception {
        JSONObject state = store.load();
        if (!state.optBoolean("dirty") && !state.has("send_after"))
            store.save(value.fields(state).put("base", value.fields(new JSONObject())));
    }

    synchronized Value offline() throws Exception {
        JSONObject state = store.load();
        return state.has("draft") ? Value.read(state) : null;
    }

    void sync(PcClient pc) throws Exception {
        try (PcClient.Connection connection = pc.new Connection()) { sync(connection); }
    }

    void sync(PcClient.Connection connection) throws Exception {
        JSONObject saved = read();
        if (!saved.optBoolean("dirty")) return;
        Value value = Value.read(saved);
        JSONObject previous = saved.optJSONObject("base");
        Value base = previous == null ? Value.read(connection.call(person, "draft_get")) : Value.read(previous);
        JSONObject command = value.fields(PcClient.command(person, "draft_put")).put("compare_draft", true)
                .put("base_draft", base.draft()).put("base_attachments", base.attachments()).put("base_image_mode", base.imageMode());
        try { connection.call(command); }
        catch (java.io.IOException error) {
            // The write may have succeeded before the connection dropped.
            if (!value.equals(Value.read(connection.call(person, "draft_get")))) throw error;
        }
        synchronized (this) {
            JSONObject current = store.load();
            current.put("base", value.fields(new JSONObject()));
            if (Value.read(current).equals(value)) current.put("dirty", false);
            store.save(current);
        }
    }

    synchronized void beginSend(Value value, int after) throws Exception {
        beginSend(value, after, "");
    }

    synchronized void beginSend(Value value, int after, String annotation) throws Exception {
        store.save(value.fields(store.load()).put("dirty", true).put("send_after", after)
                .put("send_text", value.message()).put("send_annotation", annotation));
    }

    /** True when the exact pending command is present at the server's durable position. */
    boolean reconcile(PcClient pc) throws Exception {
        try (PcClient.Connection connection = pc.new Connection()) {
            return reconcile(connection, connection.call(person, "status"));
        }
    }

    boolean reconcile(PcClient.Connection connection, JSONObject status) throws Exception {
        JSONObject state = read();
        if (!state.has("send_after")) return false;
        int after = state.getInt("send_after");
        if (status.getInt("total") <= after && status.optBoolean("replying")) return false;
        JSONArray rows = status.getInt("total") > after ? connection.history(person, after).getJSONArray("messages") : new JSONArray();
        JSONObject first = rows.optJSONObject(0);
        boolean saved = first != null && "user".equals(first.optString("role")) && first.optString("annotation").equals(state.optString("send_annotation"))
                && state.getString("send_text").equals(first.optString("text"));
        synchronized (this) {
            JSONObject latest = store.load();
            if (after == latest.optInt("send_after", -1) && state.getString("send_text").equals(latest.optString("send_text")))
                resolve(latest, saved);
        }
        return saved;
    }

    synchronized void resolve(boolean saved) throws Exception { resolve(store.load(), saved); }

    private void resolve(JSONObject state, boolean saved) throws Exception {
        if (!state.has("send_after")) return;
        if (saved && Value.read(state).message().equals(state.getString("send_text"))) {
            new Value("", "", false).fields(state).put("dirty", true);
        }
        state.remove("send_after");
        state.remove("send_text");
        state.remove("send_annotation");
        store.save(state);
    }
}
