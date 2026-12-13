package jp.tekewo.conversation;

import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

public final class OpenAiCompatibleTest {
    public static void main(String[] args) throws Exception {
        officialApi();
        assert new OpenAiCompatible(" https://models.example/ ", "").baseUrl.equals("https://models.example/v1");
        assert new OpenAiCompatible("https://models.example:8443/api/", "secret").baseUrl.equals("https://models.example:8443/api");
        invalid(() -> new OpenAiCompatible("https://user:secret@models.example", ""));
        invalid(() -> new OpenAiCompatible("https://models.example/v1?key=secret", ""));
        invalid(() -> new OpenAiCompatible("https://models.example/v1", "secret\r\nInjected: header"));
        ChatRequest.Model model = OpenAiCompatible.models(new JSONObject("{\"data\":[{\"id\":\"test-model\"}]}")).get(0);
        assert model.slug.equals("test-model") && !model.supportsFast && model.efforts.isEmpty();
        assert !model.textOnly;
        assert OpenAiCompatible.models(new JSONObject("{\"data\":[{\"id\":\"text\",\"architecture\":{\"input_modalities\":[\"text\"]}}]}"))
                .get(0).textOnly;
        JSONArray input = new JSONArray("[{\"role\":\"user\",\"content\":\"context\"},"
                + "{\"role\":\"assistant\",\"content\":\"previous\"},"
                + "{\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"photo\"},"
                + "{\"type\":\"input_image\",\"image_url\":\"data:image/png;base64,AQ==\"}]}]");
        JSONObject payload = OpenAiCompatible.body(new ChatRequest(model, "", false), "instructions", input);
        JSONArray messages = payload.getJSONArray("messages");
        assert payload.getBoolean("stream") && !payload.has("service_tier") && !payload.has("input");
        assert messages.getJSONObject(0).getString("role").equals("system");
        assert messages.getJSONObject(1).getString("content").equals("context");
        assert messages.getJSONObject(2).getString("role").equals("assistant");
        assert messages.getJSONObject(3).getJSONArray("content").getJSONObject(1).getJSONObject("image_url")
                .getString("url").equals("data:image/png;base64,AQ==");

        StringBuilder visible = new StringBuilder();
        String content = "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"hidden\",\"content\":\"こんにちは\"},\"finish_reason\":null}]}\r\n\r\n";
        String stop = "data: {\"choices\":[{\"delta\":{\"content\":\"。\"},\"finish_reason\":\"stop\"}]}\r\n\r\n";
        assert OpenAiCompatible.read(bytes(content + stop + "data: [DONE]\n\n"), visible::append).equals("こんにちは。");
        assert visible.toString().equals("こんにちは。");
        assert OpenAiCompatible.read(bytes("{\"choices\":[{\"message\":{\"content\":\"完了\"},\"finish_reason\":\"stop\"}]}"),
                ignored -> {}).equals("完了");
        invalid(() -> OpenAiCompatible.read(bytes(content), ignored -> {}));
        invalid(() -> OpenAiCompatible.read(bytes(content + stop.replace("stop", "length")), ignored -> {}));
        invalid(() -> OpenAiCompatible.read(bytes("data: [DONE]\n\n"), ignored -> {}));
        try {
            OpenAiCompatible.read(bytes("data: {\"error\":{\"code\":\"context_length_exceeded\"}}\n\n"), ignored -> {});
            throw new AssertionError("Expected a context limit");
        } catch (SseReader.StreamFailure error) { assert error.inputTooLarge; }
        System.out.println("PASS: OpenAI-compatible endpoint, request and response handling");
    }

    private static void officialApi() throws Exception {
        invalid(() -> OpenAiCompatible.openAi(""));
        invalid(() -> OpenAiCompatible.openAi("not-a-project-key"));
        String key = "sk-proj-synthetic_key_for_local_test_only";
        OpenAiCompatible api = OpenAiCompatible.openAi(" " + key + "\n");
        assert api.apiKey.equals(key) && api.official;
        assert api.endpoint().equals("https://api.openai.com/v1/responses");
        JSONObject legacy = new JSONObject().put("active", true).put("base_url", "https://models.example/v1")
                .put("api_key", "custom-only");
        OpenAiCompatible.Routes old = OpenAiCompatible.Routes.load(legacy);
        assert old.active == old.custom && !old.active.official;
        assert old.active.endpoint().equals("https://models.example/v1/chat/completions");
        JSONObject saved = new OpenAiCompatible.Routes(api, old.custom).save();
        assert saved.getString("api_key").equals("custom-only") && !saved.getBoolean("active");
        OpenAiCompatible.Routes restored = OpenAiCompatible.Routes.load(saved);
        assert restored.active.apiKey.equals(key) && restored.active.endpoint().equals(api.endpoint());
        assert restored.custom.apiKey.equals("custom-only");
        JSONObject off = new OpenAiCompatible.Routes(null, restored.custom).save();
        assert !off.has("openai_key") && OpenAiCompatible.Routes.load(off).active == null;
        invalid(() -> OpenAiCompatible.Routes.load(saved.put("openai_key", "")));

        JSONArray ids = new JSONArray();
        for (String id : new String[]{"gpt-image-2", "text-embedding-3-small", "gpt-5-codex", "gpt-audio"})
            ids.put(new JSONObject().put("id", id));
        JSONObject catalog = new JSONObject().put("data", ids);
        invalid(() -> api.availableModels(catalog));
        ids.put(new JSONObject().put("id", "gpt-6.1-terra")).put(new JSONObject().put("id", "gpt-5.4-mini"));
        java.util.List<ChatRequest.Model> models = api.availableModels(catalog);
        assert models.size() == 2 && models.get(0).slug.equals("gpt-5.4-mini");
        assert old.active.availableModels(catalog).size() == 6;
        JSONObject body = new ChatRequest(models.get(0), "", false).body("test",
                new JSONArray().put(new JSONObject().put("role", "user").put("content", "hello")));
        assert !body.getBoolean("store") && body.getBoolean("stream") && body.has("input");
        assert !body.has("reasoning");
        ids.put(new JSONObject().put("id", "gpt-6.3-astra")).put(new JSONObject().put("id", "gpt-6-luna"))
                .put(new JSONObject().put("id", "gpt-5.6-luna")).put(new JSONObject().put("id", "gpt-6-luna-2026-01-01"));
        java.util.List<ChatRequest.Model> official = api.availableModels(catalog);
        assert official.size() == 5 && official.get(0).slug.equals("gpt-5.4-mini");
        ChatRequest.Model astra = ChatRequest.findModel(official, "gpt-6.3-astra");
        ChatRequest.Model luna = ChatRequest.findModel(official, "gpt-6-luna");
        ChatRequest.Model terra = ChatRequest.findModel(official, "gpt-6.1-terra");
        assert astra.efforts.equals(java.util.Arrays.asList("low", "medium", "high", "xhigh", "max"));
        assert luna.efforts.equals(terra.efforts) && luna.efforts.contains("none") && luna.efforts.contains("max");
        assert !official.get(0).efforts.contains("max");
        JSONArray turns = body.getJSONArray("input");
        invalid(() -> new ChatRequest(astra, "none", false).body("", turns));
        assert new ChatRequest(luna, "none", false).body("", turns).getJSONObject("reasoning").getString("effort").equals("none");
        assert new ChatRequest(astra, "low", false).body("", turns).getJSONObject("reasoning").getString("effort").equals("low");
        ChatRequest.Model custom = ChatRequest.findModel(old.active.availableModels(catalog), astra.slug);
        assert custom.efforts.isEmpty() : "A compatible endpoint can use an official-looking ID";
        assert !OpenAiCompatible.body(new ChatRequest(custom, "", false), "", turns).has("reasoning_effort");
        invalid(() -> OpenAiCompatible.body(new ChatRequest(custom, "low", false), "", turns));
        ids.put(new JSONObject().put("id", "custom").put("supported_reasoning_levels",
                new JSONArray().put("low").put(new JSONObject().put("effort", "high")).put("low")));
        ChatRequest.Model advertised = ChatRequest.findModel(old.active.availableModels(catalog), "custom");
        assert advertised.efforts.equals(java.util.Arrays.asList("low", "high"));
        JSONObject compatible = OpenAiCompatible.body(new ChatRequest(advertised, "high", false), "", turns);
        assert !compatible.has("reasoning") && compatible.getString("reasoning_effort").equals("high");
        assert api.failureMessage(429, "credit_balance_exhausted", false).contains("残高");
        assert !api.failureMessage(429, "rate_limit_exceeded", false).contains("残高");
        assert !api.failureMessage(401, key, false).contains(key);
        try {
            SseReader.readAuto(bytes("data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"credit_balance_exhausted\"}}}\n\n"), ignored -> {});
            throw new AssertionError("Expected a credit error");
        } catch (SseReader.StreamFailure error) { assert error.getMessage().contains("残高"); }
    }

    private interface Action { void run() throws Exception; }

    private static void invalid(Action action) throws Exception {
        try { action.run(); }
        catch (IOException expected) { return; }
        throw new AssertionError("Expected invalid input to be rejected");
    }

    private static ByteArrayInputStream bytes(String value) {
        return new ByteArrayInputStream(value.getBytes(StandardCharsets.UTF_8));
    }
}
