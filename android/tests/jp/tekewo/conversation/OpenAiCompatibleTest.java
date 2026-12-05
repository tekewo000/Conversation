package jp.tekewo.conversation;

import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;

public final class OpenAiCompatibleTest {
    public static void main(String[] args) throws Exception {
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
