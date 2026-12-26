package jp.tekewo.conversation;

import android.content.Context;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Test;
import static org.junit.Assert.*;
import static java.nio.charset.StandardCharsets.UTF_8;

public class RecallDeviceTest {
    private static JSONObject read(String query) throws Exception {
        String value = MainActivity.nativeContextHybrid(query.getBytes(UTF_8), new long[0]);
        assertFalse(MainActivity.nativeLastError(), value.isEmpty());
        return new JSONObject(value);
    }
    @Test public void encryptedThreadAndQuoteSurvivePersonSwitch() throws Exception {
        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        System.loadLibrary("conversation");
        PersonRegistry people = new PersonRegistry(context.getFilesDir());
        PersonDocument doc = PersonDocument.named("Recall fixture");
        PersonRegistry.Person person = people.stage(doc, null);
        byte[] path = person.directory.getAbsolutePath().getBytes(UTF_8);
        byte[] empty = new byte[0];
        synchronized (MainActivity.storeGate) {
            try {
                assertEquals("", MainActivity.nativeSwitchPerson(path, doc.importPayload(person.id).toString().getBytes(UTF_8)));
                for (int i = 0; i < 9; i++) {
                    long id = MainActivity.nativeAddMessage("user".getBytes(UTF_8), (i == 0 ? "光を忘れないよ" : "別件").getBytes(UTF_8));
                    assertTrue(id > 0);
                    assertTrue(MainActivity.nativeAddMessage("assistant".getBytes(UTF_8), "うん".getBytes(UTF_8)) > 0);
                    String payload = i == 0 ?
                        "{\"memories\":[{\"kind\":\"event\",\"subject\":\"quote\",\"key\":\"言葉\",\"text\":\"大切な言葉\",\"scope\":\"shared\",\"certainty\":\"explicit\",\"source_ids\":[1]}],"
                        + "\"continuity_delta\":{\"threads\":[{\"key\":\"旅行\",\"text\":\"京都旅行の宿は予算待ち\",\"status\":\"paused\",\"source_ids\":[1]}],"
                        + "\"episodes\":[{\"key\":\"夏祭り\",\"scene\":\"川辺\",\"emotion\":\"嬉しい\",\"scope\":\"shared\",\"text\":\"花火\",\"source_ids\":[1]}]}}"
                        : "{\"memories\":[],\"continuity_delta\":{\"threads\":[{\"key\":\"雑談"+i+"\",\"text\":\"別件\",\"status\":\"active\",\"source_ids\":["+id+"]}]}}";
                    assertEquals("", MainActivity.nativeApplyJob(i+1, payload.getBytes(UTF_8)));
                }
                assertEquals("", MainActivity.nativeSwitchPerson(empty, empty));
                assertEquals("", MainActivity.nativeSwitchPerson(path, empty));
                JSONObject trip = read("京都旅行");
                assertEquals("京都旅行の宿は予算待ち", trip.getJSONArray("recalled_threads").getJSONObject(0).getString("text"));
                JSONObject festival = read("夏祭り");
                assertEquals("光を忘れないよ", festival.getJSONArray("quotes").getJSONObject(0).getString("content"));
                assertEquals(0, read("xyzzy").getJSONArray("quotes").length());
            } finally {
                MainActivity.nativeSwitchPerson(empty, empty);
                people.discard(person);
                ((ConversationApplication)context.getApplicationContext()).deleteKeys(person.id);
            }
        }
    }
}
