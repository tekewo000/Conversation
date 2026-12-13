package jp.tekewo.conversation;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.URISyntaxException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.function.Consumer;

final class OpenAiCompatible {
    static final String OPENAI_BASE = "https://api.openai.com/v1";
    static final String CREDIT_ERROR = "OpenAI APIの残高または利用上限を確認してください。特典を使う場合は連携先の組織で発行したキーが必要です。";
    final String baseUrl, apiKey;
    final boolean official;

    static OpenAiCompatible openAi(String key) throws IOException {
        validateOpenAiKey(key.trim());
        return new OpenAiCompatible(OPENAI_BASE, key, true);
    }

    static void validateOpenAiKey(String key) throws IOException {
        if (key == null || key.length() < 20 || key.length() > 4096 || !key.matches("sk-[A-Za-z0-9_-]+"))
            throw new IOException("OpenAI APIキーの形式を確認してください。");
    }

    OpenAiCompatible(String address, String key) throws IOException {
        this(address, key, false);
    }

    private OpenAiCompatible(String address, String key, boolean official) throws IOException {
        this.official = official;
        try {
            URI uri = new URI(address.trim());
            if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null
                    || uri.getRawUserInfo() != null || uri.getRawQuery() != null || uri.getRawFragment() != null
                    || uri.getPort() == 0 || uri.getPort() > 65535 || address.length() > 2048)
                throw new URISyntaxException("", "Invalid endpoint");
            String path = uri.normalize().getRawPath().replaceAll("/+$", "");
            baseUrl = "https://" + uri.getRawAuthority() + (path.isEmpty() ? "/v1" : path);
        } catch (URISyntaxException error) {
            throw new IOException("接続先には https:// で始まるAPIのURLを入力してください。");
        }
        apiKey = key.trim();
        if (apiKey.length() > 4096 || apiKey.chars().anyMatch(value -> value < 33 || value > 126))
            throw new IOException("APIキーの形式を確認してください。");
    }

    String label() { return official ? "OpenAI API" : "OpenAI互換API"; }
    String endpoint() { return baseUrl + (official ? "/responses" : "/chat/completions"); }

    // Never pair a Platform key with a configurable URL, including after a restart.
    static final class Routes {
        final OpenAiCompatible active, custom;

        Routes(OpenAiCompatible active, OpenAiCompatible previousCustom) {
            this.active = active;
            custom = active != null && !active.official ? active : previousCustom;
        }

        static Routes load(JSONObject value) throws IOException, JSONException {
            OpenAiCompatible custom = value.optString("base_url").isEmpty() ? null
                    : new OpenAiCompatible(value.getString("base_url"), value.optString("api_key"));
            if (value.has("openai_key")) return new Routes(openAi(value.getString("openai_key")), custom);
            if (value.optBoolean("active") && custom == null) throw new IOException("APIの接続先を確認してください。");
            return new Routes(value.optBoolean("active") ? custom : null, custom);
        }

        JSONObject save() throws JSONException {
            JSONObject value = new JSONObject().put("active", active != null && !active.official);
            if (custom != null) value.put("base_url", custom.baseUrl).put("api_key", custom.apiKey);
            if (active != null && active.official) value.put("openai_key", active.apiKey);
            return value;
        }
    }

    List<ChatRequest.Model> availableModels(JSONObject catalog) throws IOException, JSONException {
        List<ChatRequest.Model> result = models(catalog, official);
        if (!official) return result;
        // /models also lists image, audio, embedding, Codex and other specialized endpoints.
        result.removeIf(model -> !model.slug.matches("gpt-[5-9](?:[.][0-9]+)?(?:-mini|-nano|-terra|-sol|-astra|-luna)?"));
        if (result.isEmpty()) throw new IOException("このプロジェクトに対応する会話モデルがありません。");
        result.sort(java.util.Comparator.comparingInt(model -> priority(model.slug)));
        return result;
    }

    private static int priority(String id) {
        if ("gpt-5.4-mini".equals(id)) return 0;
        if ("gpt-6.1-terra".equals(id)) return 1;
        if (id.endsWith("-mini") || id.endsWith("-nano")) return 2;
        return 3;
    }

    static boolean creditError(String code) {
        return "credit_balance_exhausted".equals(code) || "insufficient_quota".equals(code);
    }

    String failureMessage(int status, String code, boolean tooLarge) {
        if (status == 401 || status == 403) return label() + "のAPIキーとプロジェクトの権限を確認してください。";
        if (tooLarge) return label() + "が入力サイズ超過と応答しました。";
        if (official && creditError(code)) return CREDIT_ERROR;
        if (status == 429) return label() + "の利用制限に達しました。時間をおいて再試行してください。";
        if (status == 404) return label() + "のURLまたはモデルが見つかりません。";
        return label() + "が要求を受け付けませんでした（HTTP " + status + "）。";
    }

    static List<ChatRequest.Model> models(JSONObject catalog) throws IOException, JSONException {
        return models(catalog, false);
    }

    // OpenAI's /models provides IDs. Only offer documented levels for known Responses models.
    private static List<String> officialEfforts(String id) {
        switch (id) {
            case "gpt-6.3-astra": case "gpt-6.2-astra": case "gpt-6-astra":
            case "gpt-6.2-sol": case "gpt-6.1-sol":
                return Arrays.asList("low", "medium", "high", "xhigh", "max");
            case "gpt-6.1-terra": case "gpt-6-luna": case "gpt-6-sol":
            case "gpt-5.6": case "gpt-5.6-sol": case "gpt-5.6-terra": case "gpt-5.6-luna":
                return Arrays.asList("none", "low", "medium", "high", "xhigh", "max");
            case "gpt-5.5": case "gpt-5.4": case "gpt-5.4-mini": case "gpt-5.4-nano": case "gpt-5.2":
                return Arrays.asList("none", "low", "medium", "high", "xhigh");
            case "gpt-5.1":
                return Arrays.asList("none", "low", "medium", "high");
            default:
                return Collections.emptyList();
        }
    }

    private static List<String> advertisedEfforts(JSONObject entry) {
        JSONArray levels = entry.optJSONArray("supported_reasoning_levels");
        if (levels == null) return Collections.emptyList();
        List<String> result = new ArrayList<>();
        for (int i = 0; i < levels.length(); i++) {
            Object level = levels.opt(i);
            String value = level instanceof JSONObject ? ((JSONObject)level).optString("effort", "")
                    : level instanceof String ? (String)level : "";
            if (value.matches("none|minimal|low|medium|high|xhigh|max") && !result.contains(value)) result.add(value);
        }
        return result;
    }

    private static List<ChatRequest.Model> models(JSONObject catalog, boolean official) throws IOException, JSONException {
        JSONArray data = catalog.getJSONArray("data");
        List<ChatRequest.Model> models = new ArrayList<>();
        for (int i = 0; i < data.length(); i++) {
            JSONObject entry = data.optJSONObject(i);
            if (entry == null || !(entry.opt("id") instanceof String)) continue;
            String id = entry.getString("id");
            if (!id.trim().isEmpty()) models.add(new ChatRequest.Model(id, textOnly(entry.optJSONObject("architecture")),
                    official ? officialEfforts(id) : advertisedEfforts(entry)));
        }
        if (models.isEmpty()) throw new IOException("接続先に利用できるモデルがありません。");
        return models;
    }

    private static boolean textOnly(JSONObject architecture) {
        JSONArray modalities = architecture == null ? null : architecture.optJSONArray("input_modalities");
        return modalities != null && modalities.length() == 1 && "text".equals(modalities.optString(0));
    }

    static JSONObject body(ChatRequest request, String instructions, JSONArray input) throws IOException, JSONException {
        request.validate(input);
        JSONArray messages = new JSONArray();
        if (instructions != null && !instructions.isEmpty())
            messages.put(new JSONObject().put("role", "system").put("content", instructions));
        for (int i = 0; i < input.length(); i++) {
            JSONObject item = input.getJSONObject(i);
            Object content = item.get("content");
            if (content instanceof JSONArray) content = parts((JSONArray)content);
            messages.put(new JSONObject().put("role", item.getString("role")).put("content", content));
        }
        JSONObject body = new JSONObject().put("model", request.model.slug).put("messages", messages).put("stream", true);
        if (!request.effort.isEmpty()) body.put("reasoning_effort", request.effort);
        return body;
    }

    private static Object parts(JSONArray input) throws IOException, JSONException {
        JSONArray result = new JSONArray();
        List<String> text = new ArrayList<>();
        for (int i = 0; i < input.length(); i++) {
            JSONObject part = input.getJSONObject(i);
            switch (part.getString("type")) {
                case "input_text":
                case "output_text":
                    String value = part.getString("text");
                    text.add(value);
                    result.put(new JSONObject().put("type", "text").put("text", value));
                    break;
                case "input_image":
                    result.put(new JSONObject().put("type", "image_url")
                            .put("image_url", new JSONObject().put("url", part.getString("image_url"))));
                    break;
                case "input_file":
                    result.put(new JSONObject().put("type", "file")
                            .put("file", new JSONObject().put("filename", part.getString("filename"))
                                    .put("file_data", part.getString("file_data"))));
                    break;
                default:
                    throw new IOException("この種類の添付ファイルを互換APIへ送信できません。");
            }
        }
        return text.size() == result.length() ? String.join("\n", text) : result;
    }

    static String read(InputStream input, Consumer<String> onDelta) throws IOException {
        BufferedInputStream buffered = new BufferedInputStream(input);
        StringBuilder output = new StringBuilder();
        if (SseReader.isJson(buffered)) {
            String result = chunk(SseReader.readObject(buffered), false, output, onDelta);
            return result == null ? completed(output) : result;
        }
        return SseReader.readEvents(buffered, data -> "[DONE]".equals(data.trim())
                ? completed(output) : chunk(parse(data), true, output, onDelta));
    }

    private static JSONObject parse(String data) throws IOException {
        try { return new JSONObject(data); }
        catch (JSONException error) { throw new SseReader.StreamFailure("互換APIの応答形式を読み取れませんでした。"); }
    }

    private static String chunk(JSONObject value, boolean streamed, StringBuilder output, Consumer<String> onDelta)
            throws IOException {
        JSONObject error = value.optJSONObject("error");
        if (error != null) throw new SseReader.StreamFailure("互換APIが応答を完了できませんでした。",
                inputTooLarge(error));
        JSONArray choices = value.optJSONArray("choices");
        if (choices == null) throw new SseReader.StreamFailure("互換APIの応答に選択肢がありません。");
        JSONObject choice = choices.optJSONObject(0);
        if (choice == null) return null;
        String reason = choice.isNull("finish_reason") ? "" : choice.optString("finish_reason");
        if (!reason.isEmpty() && !reason.equals("stop"))
            throw new SseReader.StreamFailure(reason.equals("length") ? "モデルの出力上限で応答が途中で終了しました。"
                    : "互換APIがテキストの応答を完了できませんでした。");
        JSONObject message = choice.optJSONObject(streamed ? "delta" : "message");
        if (message != null && message.opt("content") instanceof String) {
            String content = message.optString("content");
            if (output.length() + content.length() > 2 * 1024 * 1024)
                throw new SseReader.StreamFailure("応答が長すぎます。会話を短くしてお試しください。");
            output.append(content);
            if (!content.isEmpty()) onDelta.accept(content);
        }
        return reason.equals("stop") ? completed(output) : null;
    }

    private static String completed(StringBuilder output) throws IOException {
        if (output.toString().trim().isEmpty()) throw new SseReader.StreamFailure("テキストの応答がありませんでした。");
        return output.toString();
    }

    static boolean inputTooLarge(JSONObject error) {
        String code = error.optString("code");
        return "context_length_exceeded".equals(code) || "exceed_context_size_error".equals(error.optString("type"))
                || error.optInt("n_prompt_tokens", 0) > error.optInt("n_ctx", Integer.MAX_VALUE);
    }
}
