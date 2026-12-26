package jp.tekewo.conversation;

import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;

/** Scores outbound model input only. No generated prose or network is required. */
public final class RecallTest {
    private static int failed;
    private static void score(String label, boolean ok) {
        System.out.println("Recall: " + label + " = " + ok);
        if (!ok) failed++;
    }

    private static JSONObject reference(JSONArray input) throws Exception {
        return new JSONObject(input.getJSONObject(0).getString("content").substring(ChatSession.REFERENCE_HEADER.length()));
    }

    public static void main(String[] args) throws Exception {
        ChatSessionTest.Store store = new ChatSessionTest.Store();
        store.add("user", "宿を選ぼう。");
        store.add("assistant", "候補は①駅前旅館、②海辺の宿。");
        store.add("user", "訂正、予算は二万円じゃなく一万円。");
        store.add("assistant", "わかったよ");
        store.add("user", "夕食は付けられる？");
        store.add("user", new String(new char[1250]).replace('\0', '旅'));
        store.add("assistant", new String(new char[1250]).replace('\0', '店'));
        new ChatSession(store).reply("やっぱり2つ目にする", true, (instructions, input, delta) -> {
            String payload = input.toString();
            score("ordered choices", payload.contains("①駅前旅館、②海辺の宿"));
            score("latest correction", payload.contains("二万円じゃなく一万円"));
            score("question retained", payload.contains("夕食は付けられる？"));
            score("current turn once", payload.indexOf("やっぱり2つ目") == payload.lastIndexOf("やっぱり2つ目"));
            System.out.println("Recall: request bytes = " + (instructions + input).getBytes(StandardCharsets.UTF_8).length);
            return "確認するね";
        }, new ChatSessionTest.Listener());
        store.continuity.put("threads", new JSONArray()
                .put(new JSONObject().put("key","映画").put("status","resolved").put("text","映画は鑑賞済み").put("source_ids",new JSONArray("[1]")))
                .put(new JSONObject().put("key","旅行").put("status","paused").put("text","旅行の宿は予算の返事待ち").put("source_ids",new JSONArray("[2,3]"))));
        ChatSession.initiative(store.context(""), (instructions, input, delta) -> {
            JSONObject ref = reference(input);
            score("open follow-up", ref.optString("follow_up").contains("旅行"));
            score("resolved excluded", !ref.optString("follow_up").contains("映画"));
            return "{\"message\":null}";
        });
        store.add("assistant", "旅行の宿はどうする？");
        assert Recall.followUp(store.continuity, store.context("").getJSONArray("messages")) == null;
        store.continuity.getJSONArray("threads").getJSONObject(1).put("status","resolved");
        assert Recall.followUp(store.continuity, store.context("").getJSONArray("messages")) == null;
        String longQuery = "前置き" + new String(new char[200]).replace('\0', '旅') + "京都旅行の宿は？";
        assert Recall.lookup(longQuery).endsWith("京都旅行の宿は？") && Recall.lookup(longQuery).length() == 64;
        JSONObject state = new JSONObject().put("assistant_state", new JSONObject()
                .put("emotion", "驚いた").put("source_ids", new JSONArray("[1,2]")));
        JSONArray turns = new JSONArray().put(new JSONObject().put("role","user").put("id", 3).put("content","今の話を続けて"));
        assert Recall.feelingWeight(state, turns) == null;
        turns.getJSONObject(0).put("id", 12);
        assert "fading".equals(Recall.feelingWeight(state, turns));
        turns.getJSONObject(0).put("id", 27);
        assert "past".equals(Recall.feelingWeight(state, turns));
        turns.getJSONObject(0).put("id", 3).put("content","（3か月後）");
        assert "past".equals(Recall.feelingWeight(state, turns));
        assert state.getJSONObject("assistant_state").getString("emotion").equals("驚いた");
        assert ChatSession.recallQuery("やっぱり2つ目にする",store.context("")).contains("海辺の宿");
        assert !Recall.working(new JSONArray()
                .put(new JSONObject().put("id",1).put("role","user").put("content","訂正"))
                .put(new JSONObject().put("id",20)),1).has("correction");
        if (failed != 0) throw new AssertionError(failed + " recall failures");
    }
}
