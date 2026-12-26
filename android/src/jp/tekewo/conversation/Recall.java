package jp.tekewo.conversation;

import java.util.regex.Pattern;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Selection over saved dialogue. Never write a guessed decision back to the store. */
final class Recall {
    private Recall() {}
    private static final Pattern CHOICES = Pattern.compile(
            "候補|選択肢|[①-⑩]|[一二三四五1-9１-９](?:つ目|番目|案目)|(?:^|\\s)[1１][.．、)]|どっち|どちら");
    private static final Pattern CORRECTION = Pattern.compile(
            "訂正|じゃなく|ではなく|取り消|やっぱり|変更|に決め|にするよ|にしよう|正しくは|間違[いえ]");
    private static final Pattern SPEAKER = Pattern.compile("^[（(][^()（）\\n]{1,32}[)）]");
    private static final Pattern ORDINAL = Pattern.compile(
            "^(?:うん|じゃあ|やっぱり|なら|それなら|では|、| )*(?:[①-⑩]|[一二三四五六七八九1-9１-９](?:つ目|番)|最初の|最後の|後者|前者|そっち|あっち)");

    static boolean ordinal(String text) { return text.length() <= 48 && ORDINAL.matcher(text.trim()).find(); }

    static String lookup(String text) {
        if (text.codePointCount(0, text.length()) <= 64) return text;
        return text.substring(0, text.offsetByCodePoints(0, 23)) + " "
                + text.substring(text.offsetByCodePoints(text.length(), -40));
    }

    private static final Pattern TIME_SKIP = Pattern.compile(
            "^[（(]?(?:翌朝|翌日|次の日|数日後|[0-9０-９一二三四五六七八九十数]+(?:日|週間|[ヶかカ]月|年)後)(?:[）)。、\\s]|$)");

    // The distance is measured from the feeling's own evidence, not the most
    // recent unrelated consolidation. Keep the original and relationship intact.
    static String feelingWeight(JSONObject state, JSONArray turns) throws JSONException {
        JSONObject mood = state.optJSONObject("assistant_state");
        if (mood == null || turns.length() == 0) return null;
        JSONArray ids = mood.optJSONArray("source_ids");
        long through = state.optLong("assistant_state_through_id");
        if (ids != null) for (int j = 0; j < ids.length(); j++) through = Math.max(through, ids.getLong(j));
        if (through <= 0) return null;
        long latest = turns.getJSONObject(turns.length() - 1).getLong("id");
        for (int j = turns.length() - 1; j >= 0; j--) {
            JSONObject row = turns.getJSONObject(j);
            if (row.getLong("id") <= through) break;
            if ("user".equals(row.optString("role")) && !"meta".equals(row.optString("annotation"))
                    && TIME_SKIP.matcher(row.optString("content").trim()).find()) return "past";
        }
        if (latest - through > 24) return "past";
        return latest - through > 8 ? "fading" : null;
    }

    // Source IDs can be sparse because the store also returns old evidence.
    // Never mistake that evidence for the dialogue in progress.
    static JSONObject working(JSONArray turns, int current) throws JSONException {
        JSONObject frame = new JSONObject();
        long latest = turns.getJSONObject(current).getLong("id");
        for (int i = current - 1; i >= 0; i--) {
            JSONObject row = turns.getJSONObject(i);
            long id = row.getLong("id");
            if (id < latest - 12) break;
            if (!row.optString("annotation").isEmpty()) continue;
            String text = row.getString("content");
            boolean user = "user".equals(row.getString("role"));
            if (!frame.has("choices") && CHOICES.matcher(text).find()
                    && (!ordinal(text) || text.contains("②"))) frame.put("choices", id);
            if (user && !frame.has("correction") && CORRECTION.matcher(text).find()) frame.put("correction", id);
            if (user && text.length() <= 128 && !frame.has("speaker") && SPEAKER.matcher(text).find()) frame.put("speaker", id);
            if (user && !frame.has("question") && (text.contains("？") || text.contains("?"))) frame.put("question", id);
        }
        return frame;
    }

    // A candidate for a natural opening, not permission to send. Exclude resolved
    // topics, a just-raised question, and a topic the assistant has already revisited.
    static JSONObject followUp(JSONObject state, JSONArray turns) throws JSONException {
        JSONArray threads = state.optJSONArray("threads");
        if (threads == null) return null;
        JSONObject best = null;
        long newest = 0;
        for (int i = 0; i < threads.length(); i++) {
            JSONObject thread = threads.getJSONObject(i);
            String status = thread.optString("status"), key = thread.optString("key");
            if (!("active".equals(status) || "paused".equals(status)) || key.isEmpty()) continue;
            JSONArray ids = thread.optJSONArray("source_ids");
            if (ids == null) continue;
            long through = 0;
            for (int j = 0; j < ids.length(); j++) through = Math.max(through, ids.getLong(j));
            if (through <= newest || turns.length() == 0
                    || turns.getJSONObject(turns.length()-1).getLong("id") - through < 4) continue;
            boolean repeated = false;
            for (int j = turns.length()-1; j >= Math.max(0, turns.length()-12); j--) {
                JSONObject row = turns.getJSONObject(j);
                if (row.getLong("id") <= through) break;
                if ("assistant".equals(row.optString("role")) && row.optString("content").contains(key)) {
                    repeated = true;
                    break;
                }
            }
            if (!repeated) { best = thread; newest = through; }
        }
        return best;
    }
}
