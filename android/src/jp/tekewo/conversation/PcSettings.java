package jp.tekewo.conversation;

import java.io.IOException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

record PcSettings(String revision, Selection reply, Selection memory, List<Model> models, String usage) {
    record Selection(String model, String effort, boolean fast) {
        static Selection read(JSONObject source, String role) throws JSONException {
            return new Selection(source.getString(role + "_model"), source.getString(role + "_effort"),
                    source.getBoolean(role + "_fast"));
        }

        void write(JSONObject target, String role) throws JSONException {
            target.put(role + "_model", model).put(role + "_effort", effort).put(role + "_fast", fast);
        }
    }

    record Model(String id, String label, List<String> efforts, boolean fast) {
        boolean supports(Selection selection) {
            return (selection.effort().isEmpty() || efforts.contains(selection.effort())) && (!selection.fast() || fast);
        }

        Selection select(Selection previous) {
            return new Selection(id, efforts.contains(previous.effort()) ? previous.effort() : "", fast && previous.fast());
        }
    }

    static PcSettings read(JSONObject source) throws IOException {
        try {
            List<Model> models = new ArrayList<>();
            JSONArray list = source.getJSONArray("models");
            for (int i = 0; i < list.length(); i++) {
                JSONObject model = list.getJSONObject(i);
                JSONArray levels = model.getJSONArray("efforts");
                List<String> efforts = new ArrayList<>();
                for (int j = 0; j < levels.length(); j++) {
                    String level = levels.getString(j);
                    if (!level.isEmpty() && !efforts.contains(level)) efforts.add(level);
                }
                String id = model.getString("id");
                String label = model.getString("label");
                models.add(new Model(id, label.isEmpty() ? id : label, Collections.unmodifiableList(efforts), model.getBoolean("fast")));
            }
            return new PcSettings(source.getString("revision"), Selection.read(source, "reply"), Selection.read(source, "memory"),
                    Collections.unmodifiableList(models), source.optString("usage"));
        } catch (JSONException error) {
            throw new IOException("PC のモデル設定を読み込めません。PC ホストのバージョンを確認してください。", error);
        }
    }

    JSONObject saveCommand() throws JSONException {
        JSONObject command = new JSONObject().put("op", "settings_set").put("revision", revision);
        reply.write(command, "reply");
        memory.write(command, "memory");
        return command;
    }

    Model model(String id) {
        for (Model model : models) if (model.id().equals(id)) return model;
        return null;
    }

    Selection selection(boolean forMemory) { return forMemory ? memory : reply; }

    PcSettings withSelection(boolean forMemory, Selection value) {
        return new PcSettings(revision, forMemory ? reply : value, forMemory ? value : memory, models, usage);
    }
}
