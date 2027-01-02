package jp.tekewo.conversation;

import org.json.JSONArray;
import org.json.JSONObject;
import org.json.JSONException;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Collections;

final class ChatRequest {
    static final class Model {
        final String slug, displayName;
        final List<String> efforts;
        final boolean supportsFast;
        final boolean textOnly;

        Model(String id, boolean textOnly, List<String> efforts) {
            slug = displayName = id;
            this.textOnly = textOnly;
            this.efforts = Collections.unmodifiableList(new ArrayList<>(efforts));
            supportsFast = false;
        }

        Model(JSONObject value) throws JSONException {
            slug = value.getString("slug");
            displayName = value.getString("display_name");
            textOnly = value.optBoolean("text_only");
            List<String> supported = new ArrayList<>();
            JSONArray levels = value.optJSONArray("supported_reasoning_levels");
            if (levels != null) for (int i = 0; i < levels.length(); i++) {
                String effort = levels.getJSONObject(i).getString("effort");
                if (!effort.isEmpty() && !supported.contains(effort)) supported.add(effort);
            }
            efforts = Collections.unmodifiableList(supported);
            boolean priority = false;
            JSONArray tiers = value.optJSONArray("service_tiers");
            if (tiers != null) for (int i = 0; i < tiers.length(); i++)
                priority |= "priority".equals(tiers.getJSONObject(i).optString("id"));
            else {
                JSONArray legacy = value.optJSONArray("additional_speed_tiers");
                if (legacy != null) for (int i = 0; i < legacy.length(); i++)
                    priority |= "fast".equals(legacy.optString(i));
            }
            supportsFast = priority;
        }
    }

    static String memoryPreference(String conversationPreference) {
        return "memory_" + conversationPreference;
    }

    static String effortPreference(String conversationPreference, boolean memory, String slug) {
        return "effort:" + (memory ? memoryPreference(conversationPreference) : conversationPreference) + ":" + slug;
    }

    static Model findModel(List<Model> models, String slug) {
        if (models != null) for (Model model : models) if (model.slug.equals(slug)) return model;
        return null;
    }

    static Model memoryModel(List<Model> models, String conversation, String memory) throws IOException {
        if (models.isEmpty()) throw new IOException("利用できるモデルがありません。");
        if (memory.isEmpty()) {
            Model selected = findModel(models, conversation);
            return selected == null ? models.get(0) : selected;
        }
        Model selected = findModel(models, memory);
        if (selected == null) throw new IOException("記憶整理用のモデルが利用できません。「モデルと応答」で選び直してください。");
        return selected;
    }

    final Model model;
    final String effort;
    final boolean fast;
    final String cacheKey;

    ChatRequest(Model model, String effort, boolean fast) {
        this(model, effort, fast, "");
    }

    ChatRequest(Model model, String effort, boolean fast, String cacheKey) {
        this.model = model;
        this.effort = effort;
        this.fast = fast;
        this.cacheKey = cacheKey == null ? "" : cacheKey.trim();
    }

    ChatRequest withCacheKey(String key) {
        if (key == null) return this;
        String trimmed = key.trim();
        if (trimmed.isEmpty() || trimmed.length() > 64) return this;
        return new ChatRequest(model, effort, fast, trimmed);
    }

    void validate(JSONArray input) throws IOException {
        if (model == null || model.slug.isEmpty() || input == null || input.length() == 0)
            throw new IOException("モデルとメッセージを指定してください。");
        if (effort == null || (!effort.isEmpty() && !model.efforts.contains(effort)))
            throw new IOException("このモデルでは選択したEffortを利用できません。設定を選び直してください。");
        if (fast && !model.supportsFast) throw new IOException("このモデルではFastを利用できません。");
        if (cacheKey.length() > 64) throw new IOException("キャッシュキーが不正です。");
    }

    JSONObject body(String instructions, JSONArray input) throws IOException, JSONException {
        validate(input);
        JSONObject body = new JSONObject().put("model", model.slug).put("instructions", instructions == null ? "" : instructions)
                .put("input", input).put("stream", true).put("store", false)
                .put("service_tier", fast ? "priority" : "default");
        if (!effort.isEmpty()) body.put("reasoning", new JSONObject().put("effort", effort));
        if (!cacheKey.isEmpty()) body.put("prompt_cache_key", cacheKey);
        return body;
    }
}
