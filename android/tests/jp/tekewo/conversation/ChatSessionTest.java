package jp.tekewo.conversation;

import org.json.JSONArray;
import org.json.JSONObject;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;

public final class ChatSessionTest {
    static class Store implements ChatSession.Store {
        final List<String> roles = new ArrayList<>();
        final List<String> texts = new ArrayList<>();
        boolean pending = true, reject;
        JSONObject person, continuity = new JSONObject(), persona = new JSONObject().put("revision", 0).put("through_id", 0).put("fields", new JSONArray());
        JSONObject personaJob = new JSONObject();
        int applied, personaApplied;
        long personaThrough;
        String personaPayload;
        String replyState;
        public long add(String role, String text) { roles.add(role); texts.add(text); return roles.size(); }
        public long addReply(String text, String state) { replyState = state; return add("assistant", text); }
        public JSONObject context(String query) throws Exception {
            JSONArray turns = new JSONArray();
            for (int i = 0; i < roles.size(); ++i) turns.put(new JSONObject().put("id", i + 1)
                    .put("role", roles.get(i)).put("content", texts.get(i)).put("created_at", "2026-11-13T14:00:00Z"));
            return new JSONObject().put("messages", turns).put("memories", new JSONArray()).put("person", person).put("persona", persona).put("continuity", continuity);
        }
        public JSONObject pending() throws Exception {
            return pending ? new JSONObject().put("id", 1).put("messages", context("").getJSONArray("messages")) : new JSONObject();
        }
        public void apply(long job, String payload) throws Exception {
            if (reject) throw new IOException("Invalid source");
            assert job == 1 && payload.equals("{\"memories\":[]}");
            applied++; pending = false;
        }
        public JSONObject pendingPersona() { return personaJob; }
        public void applyPersona(long throughId, String payload) throws Exception {
            new JSONObject(payload).getJSONArray("changes");
            personaThrough = throughId; personaPayload = payload; personaApplied++; personaJob = new JSONObject();
        }
    }
    static class Listener implements ChatSession.Listener {
        int users, replies;
        String stream, warning;
        public void userSaved() { users++; }
        public void streaming(String text) { stream = text; }
        public void replySaved() { replies++; }
        public void memoryStatus(String error) { warning = error; }
    }
    public static void main(String[] arguments) throws Exception {
        failedExtractionHandsOffWhenRebuildingWasRequestedMidFlight();
        rebuildRequestedDuringExtractionDefersReflectionBeforeItsRequest();
        rebuildRequestedDuringReflectionHandsOffWithoutLosingTheReview();
        extractionCanContinueWhileAnUnsupportedPersonaReviewStaysPending();
        nonReplyNotesStayOutOfSpokenDialogueAndReachTheNextReply();
        inlineDialogueReachesTheModelAsOneTurnWithNotationGuidance();
        hierarchySourcesReachExtractionAndIdleWorkMakesNoRequests();
        burstExtraction();
        memoryBatchBoundaryComesFromTheStoreNotTheModel();
        memoryPayloadAcceptsThirtyDetailedScenesAndRejectsOversizedResults();
        cancelledRetrievalDoesNotStartTransport();
        replySavesFeelingWithoutAnotherRequestOrVisibleMetadata();
        incompleteReplyStateCannotCommitAReply();
        missingReplyStateKeepsTheAnswerAndPreviousFeeling();
        replyRetrievalReceivesFullTextWithoutChangingExtraction();
        initiativeCanOpenAnEmptyConversationOrStaySilent();
        initiativeUsesTextWithoutActingAsTheUser();
        initiativeRejectsInvalidOutput();
        importantWordsReachTheReplyAsOriginalReferenceText();
        ambiguousFollowUpUsesCurrentThreadForRetrieval();
        currentProfileFactsReachReply();
        assistantFeelingAndOldEvidenceReachReplyAndExtraction();
        relationshipAndOldEvidenceReachUnrelatedReplyAndExtraction();
        reflectionReceivesRelationshipAndItsOriginalEvidence();
        replyDoesNotWaitForMemory();
        compactReplyPreservesRetrievedEpisodesAndRecentMedia();
        budgetedDialogueKeepsStateAndEvidence();
        trimmingDoesNotShiftMediaOrDropQuoteText();
        compactInstructionsFollowTheActualDialogue();
        blockSlidingRetainsSixtyMessagesAndStabilizesPrefix();
        internalLabelsNeverReachReplyText();
        Store continuing = new Store() {
            @Override public JSONObject pending() throws Exception {
                if (!pending) return new JSONObject();
                JSONArray lastPair = new JSONArray();
                for (int i = roles.size() - 2; i < roles.size(); i++) lastPair.put(new JSONObject().put("id", i + 1).put("role", roles.get(i)).put("content", texts.get(i)));
                return new JSONObject().put("id", 1).put("messages", lastPair);
            }
        };
        continuing.continuity = new JSONObject("{\"through_id\":2,\"threads\":[{\"key\":\"trip\",\"status\":\"active\",\"text\":\"候補は京都、金沢、松本。未決定。\",\"source_ids\":[1,2]}],\"episodes\":[]}");
        continuing.add("user", "候補は京都、金沢、松本");
        continuing.add("assistant", "まだ決めていないね");
        for (int i = 0; i < 10; i++) { continuing.add("user", "別の話題"); continuing.add("assistant", "雑談"); }
        replyAndOrganize(new ChatSession(continuing),"二つ目にしよう", true, (instructions, input, delta) -> {
            JSONObject data = instructions.equals(ChatSession.EXTRACT)
                    ? new JSONObject(input.getJSONObject(0).getString("content"))
                    : dynamicReference(input);
            assert data.getJSONObject("continuity").getJSONArray("threads").getJSONObject(0).getString("text").contains("金沢");
            if (instructions.equals(ChatSession.EXTRACT)) {
                assert data.getJSONArray("evidence").length() == 14;
                assert data.getJSONArray("evidence").getJSONObject(13).getLong("id") == 22;
                assert data.getJSONObject("job").getJSONArray("messages").getJSONObject(0).getLong("id") == 23;
                assert data.getJSONArray("evidence").getJSONObject(0).getLong("id") == 1;
                return "{\"memories\":[]}";
            }
            assert data.getJSONArray("history").getJSONObject(0).getLong("id") == 1;
            return "金沢にしよう";
        }, new Listener());
        Store backlog = new Store() {
            @Override public JSONObject pending() throws Exception {
                if (!pending) return new JSONObject();
                JSONArray old = new JSONArray();
                for (int i = 0; i < 2; i++) old.put(new JSONObject().put("id", i + 1).put("role", roles.get(i)).put("content", texts.get(i)));
                return new JSONObject().put("id", 1).put("messages", old);
            }
            @Override public JSONObject context(String query) throws Exception {
                JSONObject result = super.context(query);
                if (result.getJSONArray("messages").length() > 0)
                    result.getJSONArray("messages").getJSONObject(0).put("truncated", true);
                return result;
            }
        };
        backlog.add("user", "昔の発言の抜粋"); backlog.add("assistant", "昔の返答");
        backlog.add("user", "後からの訂正"); backlog.add("assistant", "新しい返答");
        replyAndOrganize(new ChatSession(backlog),"今の質問", true, (instructions, input, delta) -> {
            if (instructions.equals(ChatSession.EXTRACT)) {
                JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
                JSONArray evidence = data.getJSONArray("evidence");
                assert evidence.length() == 0 : "Neither job duplicates nor newer messages belong in evidence";
                assert data.getJSONObject("job").getJSONArray("messages").getJSONObject(1).getLong("id") == 2;
                return "{\"memories\":[]}";
            }
            assert dynamicReference(input).getJSONArray("history").getJSONObject(0).getBoolean("truncated");
            assert !input.getJSONObject(input.length() - 1).getString("content").contains("[原文の一部");
            return "返答";
        }, new Listener());
        String emoji = new String(new int[]{0x1f3be}, 0, 1);
        StringBuilder longQuery = new StringBuilder();
        for (int i = 0; i < 100; ++i) longQuery.append(emoji);
        String bounded = ChatSession.query(longQuery.toString());
        assert bounded.codePointCount(0, bounded.length()) == 64;
        assert bounded.getBytes("UTF-8").length == 256;
        assert ChatSession.jsonPayload("```json\n{\"memories\":[]}\n```").equals("{\"memories\":[]}");
        try { ChatSession.jsonPayload("{} trailing"); throw new AssertionError(); } catch (IOException expected) {}

        Store ok = new Store(); Listener events = new Listener(); ChatSession session = new ChatSession(ok);
        replyAndOrganize(session,"またゲームしよう", true, (instructions, input, delta) -> {
            if (instructions.equals(ChatSession.EXTRACT)) {
                JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
                assert data.getJSONObject("job").getJSONArray("messages").length() == 2;
                assert data.getJSONObject("job").getJSONArray("messages").getJSONObject(0).getString("role").equals("user");
                return "{\"memories\":[]}";
            }
            assert ok.roles.size() == 1;
            delta.accept("やろう"); delta.accept("！"); return "やろう！";
        }, events);
        assert ok.roles.size() == 2 && ok.roles.get(1).equals("assistant");
        assert events.users == 1 && events.replies == 1 && events.stream.equals("やろう！");
        assert ok.applied == 1 && !ok.pending && events.warning == null;

        Store failed = new Store(); Listener failure = new Listener();
        try {
            replyAndOrganize(new ChatSession(failed),"こんにちは", true, (instructions, input, delta) -> {
                delta.accept("途中"); throw new IOException("network interrupted");
            }, failure);
            throw new AssertionError();
        } catch (IOException expected) {}
        assert failed.roles.size() == 1 && failure.replies == 0 && failed.applied == 0;

        Store cancelled = new Store(); ChatSession cancel = new ChatSession(cancelled);
        try {
            replyAndOrganize(cancel,"中断", true, (instructions, input, delta) -> {
                delta.accept("途中"); cancel.cancel(); return "確定させない";
            }, new Listener());
            throw new AssertionError();
        } catch (IOException expected) {}
        assert cancelled.roles.size() == 1;

        Store invalidMemory = new Store(); invalidMemory.reject = true; Listener warning = new Listener();
        replyAndOrganize(new ChatSession(invalidMemory),"保存", true, (instructions, input, delta) ->
                instructions.equals(ChatSession.EXTRACT) ? "{\"memories\":[]}" : "返答", warning);
        assert invalidMemory.roles.size() == 2 && invalidMemory.pending && warning.warning != null;

        Store retry = new Store(); retry.add("user", "再試行");
        replyAndOrganize(new ChatSession(retry),"再試行", false, (instructions, input, delta) ->
                instructions.equals(ChatSession.EXTRACT) ? "{\"memories\":[]}" : "返答", new Listener());
        assert retry.roles.size() == 2;
        Store truncatedContext = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                JSONObject result = super.context(query);
                JSONArray turns = result.getJSONArray("messages");
                for (int i = 0; i < turns.length(); ++i) {
                    JSONObject turn = turns.getJSONObject(i);
                    String text = turn.getString("content");
                    if (text.length() > 512) turn.put("content", text.substring(0, 512));
                }
                return result;
            }
        };
        StringBuilder longMessage = new StringBuilder();
        for (int i = 0; i < 800; ++i) longMessage.append("あ");
        longMessage.append("最後の質問");
        replyAndOrganize(new ChatSession(truncatedContext),longMessage.toString(), true, (instructions, input, delta) -> {
            if (instructions.equals(ChatSession.EXTRACT)) return "{\"memories\":[]}";
            assert input.getJSONObject(input.length() - 1).getString("content").endsWith("最後の質問");
            assert input.getJSONObject(input.length() - 1).getString("content").equals(longMessage.toString());
            return "全文に返答";
        }, new Listener());
        String[] profiles = {"一人称は私。静かに短く話す。", "一人称は俺。快活に率直に話す。"};
        for (int person = 0; person < profiles.length; ++person) {
            final String profile = profiles[person], otherProfile = profiles[1 - person];
            Store selected = new Store();
            selected.person = new JSONObject().put("id", "person-" + person).put("name", "人物" + person).put("profile", profile);
            replyAndOrganize(new ChatSession(selected),"無関係な新しい話題", true, (instructions, input, delta) -> {
                if (instructions.equals(ChatSession.EXTRACT)) {
                    JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
                    assert data.getJSONObject("person").getString("profile").equals(profile);
                    assert data.getJSONObject("job").getJSONArray("messages").length() == 2;
                    assert instructions.contains("reported_handover") && instructions.contains("source_ids");
                    return "{\"memories\":[]}";
                }
                assert instructions.contains(profile) && !instructions.contains(otherProfile);
                assert instructions.contains("新しい明示的な発言") && instructions.contains("更新済みの記憶を優先");
                assert !instructions.startsWith("あなたはユーザーと継続して会話する親しい友達です。");
                assert input.length() == 3; // Static profile, dynamic reference, plus this real user message only.
                assert input.getJSONObject(2).getString("content").endsWith("無関係な新しい話題");
                assert dynamicReference(input).getJSONArray("memories").length() == 0;
                return "人物に沿った返答";
            }, new Listener());
            assert selected.applied == 1;
        }
        currentPersonaReachesReplyAndExtraction();
        reflectionRunsWithoutMemoryJob();
        reflectionWaitsForThreeMemoryBatches();
        reflectionFailurePreservesReplyAndRetry();
        cancelledReflectionDoesNotCommit();
        rejectedReflectionStaysPending();
        rejectedReflectionIsCorrectedWithValidationFeedback();
        cancelledReflectionCorrectionMakesNoFurtherRequest();
        System.out.println("PASS: chat completion, cancellation, raw evidence, memory retry, query bounds, persona context and reflection retry");
    }

    static void failedExtractionHandsOffWhenRebuildingWasRequestedMidFlight() throws Exception {
        boolean[] rebuilding = {false};
        Store store = new Store() { @Override public boolean rebuildPending() { return rebuilding[0]; } };
        store.add("user", "原文"); store.add("assistant", "返答");
        boolean more = new ChatSession(store).processMemories((instructions, input, delta) -> {
            rebuilding[0] = true;
            throw new IOException("Expected at most six threads and thirty episodes.");
        }, 1);
        assert more && store.pending && store.applied == 0;
    }

    static void rebuildRequestedDuringExtractionDefersReflectionBeforeItsRequest() throws Exception {
        boolean[] rebuilding = {false};
        Store store = new Store() { @Override public boolean rebuildPending() { return rebuilding[0]; } };
        store.personaJob = reflectionJob(); store.add("user", "原文"); store.add("assistant", "返答");
        boolean more = new ChatSession(store).processMemories((instructions, input, delta) -> {
            if (!instructions.equals(ChatSession.EXTRACT)) throw new AssertionError("A newly requested rebuild must precede optional reflection");
            rebuilding[0] = true;
            return "{\"memories\":[]}";
        }, 1);
        assert more && store.applied == 1 && store.personaApplied == 0 && store.personaJob.getLong("through_id") == 36;
    }

    static void rebuildRequestedDuringReflectionHandsOffWithoutLosingTheReview() throws Exception {
        boolean[] rebuilding = {false};
        Store store = new Store() {
            @Override public boolean rebuildPending() { return rebuilding[0]; }
        };
        store.pending = false; store.personaJob = reflectionJob();
        ChatSession session = new ChatSession(store);
        boolean more = session.processMemories((instructions, input, delta) -> {
            rebuilding[0] = true;
            throw new IOException("Persona review is stale or unsupported.");
        }, 1);
        assert more && store.personaApplied == 0 && store.personaJob.getLong("through_id") == 36;
        rebuilding[0] = false;
        session.processMemories((instructions, input, delta) -> "{\"changes\":[]}", 1);
        assert store.personaApplied == 1;
    }

    static void extractionCanContinueWhileAnUnsupportedPersonaReviewStaysPending() throws Exception {
        Store store = new Store() {
            @Override public JSONObject pendingPersona() { throw new AssertionError("Optional reflection must not block explicit historical rebuilding"); }
        };
        store.personaJob = reflectionJob();
        store.add("user", "新しい会話の原文");
        store.add("assistant", "会話の返答");
        new ChatSession(store).extractMemories((instructions, input, delta) -> {
            if (!instructions.equals(ChatSession.EXTRACT)) throw new AssertionError("Unexpected persona request");
            return "{\"memories\":[]}";
        }, 1);
        assert store.applied == 1 && !store.pending;
        assert store.personaJob.getLong("through_id") == 36 : "Deferring reflection must preserve its pending work";
    }

    static void nonReplyNotesStayOutOfSpokenDialogueAndReachTheNextReply() throws Exception {
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                JSONObject context = super.context(query);
                JSONArray messages = context.getJSONArray("messages");
                for (int i = 0; i < messages.length(); i++) {
                    JSONObject message = messages.getJSONObject(i);
                    if (message.getString("content").equals("雨が降り始め、二人は軒下にいる")) message.put("annotation", "scene");
                    if (message.getString("content").equals("次は少し静かな雰囲気で")) message.put("annotation", "meta");
                }
                return context;
            }
        };
        ChatSession session = new ChatSession(store);
        store.add("user", "雨が降り始め、二人は軒下にいる");
        store.add("user", "次は少し静かな雰囲気で");
        session.reply("雨宿りしようか", true, (instructions, input, delta) -> {
            JSONObject reference = dynamicReference(input);
            assert instructions.contains("context_notes") && instructions.contains("scene") && instructions.contains("meta");
            JSONArray notes = reference.getJSONArray("context_notes");
            assert notes.length() == 2 && notes.getJSONObject(0).getString("kind").equals("scene");
            assert notes.getJSONObject(1).getString("kind").equals("meta");
            assert notes.getJSONObject(0).getString("text").contains("軒下");
            assert input.length() == 3 && input.getJSONObject(2).getString("content").equals("雨宿りしようか") : "Scene/meta notes are reference context, not spoken user turns";
            assert reference.getJSONArray("history").getJSONObject(0).getInt("input_index") == 2;
            assert reference.getJSONArray("history").getJSONObject(0).getLong("id") == 3;
            return "うん、ここで待とう。";
        }, new Listener());
        assert store.roles.size() == 4;
    }

    private static void budgetedDialogueKeepsStateAndEvidence() throws Exception {
        String longTurn = new String(new char[1200]).replace((char) 0, '旅');
        String exact = "夜の駅で待つよ。";
        Store store = new Store() {
            @Override public JSONObject pending() throws Exception {
                JSONArray turns = context("").getJSONArray("messages");
                return new JSONObject().put("id", 1).put("messages",
                        new JSONArray().put(turns.getJSONObject(16)).put(turns.getJSONObject(17)));
            }
            @Override public JSONObject context(String query) throws Exception {
                JSONObject snapshot = super.context(query);
                snapshot.getJSONArray("messages").getJSONObject(5).put("annotation", "scene");
                snapshot.put("quotes", new JSONArray().put(new JSONObject().put("id", 15)
                        .put("role", "assistant").put("content", exact)));
                snapshot.getJSONArray("memories").put(new JSONObject().put("text", "行き先の訂正")
                        .put("source_ids", new JSONArray().put(2)));
                return snapshot;
            }
        };
        store.persona.getJSONArray("fields").put(new JSONObject().put("field", "speaking_style").put("text", "一人称は僕"));
        store.continuity.put("relationship", new JSONObject().put("trust", "まだ慎重").put("source_ids", new JSONArray().put(1)))
                .put("assistant_state", new JSONObject().put("emotion", "ほっとした").put("source_ids", new JSONArray().put(15)));
        store.add("user", "秘密にしてほしい");
        store.add("user", "京都じゃなくて金沢だよ");
        store.add("assistant", longTurn);
        store.add("user", longTurn);
        store.add("assistant", longTurn);
        store.add("user", "現在は駅の改札前");
        for (int i = 0; i < 8; i++) store.add(i % 2 == 0 ? "user" : "assistant", longTurn + i);
        store.add("assistant", exact);
        store.add("user", "（会社の同期）");
        String current = "（心情）本当はまだ迷ってる。";
        new ChatSession(store).reply(current, true, (instructions, input, delta) -> {
            JSONObject staticRef = staticReference(input);
            JSONObject ref = dynamicReference(input);
            String payload = instructions + input;
            int bytes = payload.getBytes(java.nio.charset.StandardCharsets.UTF_8).length;
            System.out.println("Long dialogue fixture (instructions + input JSON): " + bytes + " bytes");
            assert bytes <= ChatSession.HISTORY_BYTES + 24 * 1024;
            assert staticRef.toString().contains("一人称は僕");
            assert payload.contains("一人称は僕") && payload.contains("まだ慎重") && payload.contains("ほっとした");
            assert payload.contains("秘密にしてほしい") && payload.contains("京都じゃなくて金沢だよ");
            assert payload.contains("現在は駅の改札前") && instructions.contains("（心情）");
            assert input.getJSONObject(input.length() - 1).getString("content").equals(current);
            assert payload.indexOf(exact) == payload.lastIndexOf(exact);
            int quoteIndex = ref.getJSONArray("quotes").getJSONObject(0).getInt("input_index");
            assert input.getJSONObject(quoteIndex).getString("content").equals(exact);
            JSONArray history = ref.getJSONArray("history");
            int lastId = 0;
            for (int i = 0; i < history.length(); i++) {
                JSONObject row = history.getJSONObject(i);
                int expectedIndex = (i == history.length() - 1) ? input.length() - 1 : i + 1;
                assert row.getInt("input_index") == expectedIndex && row.getInt("id") > lastId;
                lastId = row.getInt("id");
            }
            return reply("待ってるよ");
        }, new Listener());
        new ChatSession(store).extractMemories((instructions, input, delta) -> {
            String payload = instructions + input;
            int bytes = payload.getBytes(java.nio.charset.StandardCharsets.UTF_8).length;
            System.out.println("Long dialogue extraction (instructions + input JSON): " + bytes + " bytes");
            JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
            JSONArray evidence = data.getJSONArray("evidence");
            assert data.getJSONObject("job").getJSONArray("messages").length() == 2;
            assert evidence.getJSONObject(0).getLong("id") == 1;
            assert evidence.getJSONObject(evidence.length() - 1).getLong("id") == 16;
            assert payload.contains("現在は駅の改札前") && payload.contains(exact);
            assert bytes < 12000;
            return new JSONObject().put("memories", new JSONArray()).toString();
        }, 1);
        assert store.texts.size() == 18 && store.texts.get(4).equals(longTurn);
    }

    private static void trimmingDoesNotShiftMediaOrDropQuoteText() throws Exception {
        String image = "![昔の写真](attachment:" + new String(new char[64]).replace((char) 0, 'a') + ".png)";
        String block = new String(new char[2048]).replace((char) 0, '春');
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                JSONObject context = super.context(query);
                context.getJSONArray("messages").getJSONObject(1).put("truncated", true);
                return context.put("quotes", new JSONArray().put(new JSONObject().put("id", 2)
                        .put("role", "user").put("content", block + "。これが約束だよ")));
            }
        };
        store.add("user", image);
        store.add("user", block);
        store.add("assistant", block);
        store.add("user", "（過去の演出）" + block.substring(20));
        store.add("assistant", block);
        store.add("user", "約束のこと");
        store.add("assistant", "うん");
        new ChatSession(store).reply("教えて", true, (instructions, input, delta) -> {
            assert input.getJSONObject(1).getString("content").contains("過去の添付");
            assert !input.toString().contains("attachment:");
            JSONObject ref = dynamicReference(input);
            assert ref.getJSONArray("quotes").getJSONObject(0).getString("content").endsWith("これが約束だよ");
            return reply("話すね");
        }, new Listener());
    }

    private static void compactInstructionsFollowTheActualDialogue() throws Exception {
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                JSONObject snapshot = super.context(query).put("quotes", new JSONArray());
                JSONArray turns = snapshot.getJSONArray("messages");
                JSONObject last = turns.getJSONObject(turns.length() - 1);
                if (last.getString("content").startsWith("長文")) last.put("content", "長文").put("truncated", true);
                return snapshot;
            }
        };
        ChatSession session = new ChatSession(store);
        final String[] firstInstructions = {null};
        session.reply("おはよう", true, (instructions, input, delta) -> {
            firstInstructions[0] = instructions;
            assert instructions.contains("reported_handover") && instructions.contains("through_id");
            assert instructions.contains("trust") && instructions.contains("openness") && instructions.contains("<assistant_state>");
            assert instructions.contains("（指示）") && instructions.contains("context_notes") && instructions.contains("quotes");
            assert instructions.getBytes(java.nio.charset.StandardCharsets.UTF_8).length < 4000;
            return reply("おはよう");
        }, new Listener());
        String spoken = "長文の末尾にある補足です。\n(指示)少し静かに";
        session.reply(spoken, true, (instructions, input, delta) -> {
            assert instructions.equals(firstInstructions[0]) : "Reply instructions must stay identical across turns for prompt caching";
            assert input.getJSONObject(input.length() - 1).getString("content").equals(spoken);
            return reply("うん");
        }, new Listener());
        session.reply("それで？", true, (instructions, input, delta) -> {
            assert instructions.equals(firstInstructions[0]);
            assert instructions.contains("（心情）") : "Keep speaker attribution for earlier dialogue on a follow-up";
            assert instructions.contains("最新の入力分だけ") : "Old directions must not be replayed";
            assert instructions.contains("今の話者") && instructions.contains("場面・動作は引き継ぎ");
            return reply("続きを話すね");
        }, new Listener());
        session.extractMemories((instructions, input, delta) -> {
            assert instructions.getBytes(java.nio.charset.StandardCharsets.UTF_8).length < 5000;
            assert instructions.contains("job.messages") && instructions.contains("source_ids") && instructions.contains("supersedes_id");
            assert instructions.contains("continuity_delta") && instructions.contains("children") && instructions.contains("relationship");
            for (String label : ChatSession.PROFILE_SECTIONS) assert instructions.contains("profile/" + label);
            return "{\"memories\":[]}";
        }, 1);
        assert store.applied == 1;
    }

    private static void blockSlidingRetainsSixtyMessagesAndStabilizesPrefix() throws Exception {
        final boolean[] includeOldHit = {false};
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                JSONObject snapshot = super.context(query);
                JSONArray all = snapshot.getJSONArray("messages");
                JSONArray window = new JSONArray();
                long anchor = ChatSession.blockAnchorId(all.length());
                if (includeOldHit[0] && anchor > 1) window.put(all.getJSONObject(0));
                for (int i = (int) anchor - 1; i < all.length(); i++) window.put(all.getJSONObject(i));
                snapshot.put("messages", window);
                if (includeOldHit[0]) {
                    snapshot.getJSONArray("memories").put(new JSONObject().put("text", "青い本の記憶").put("source_ids", new JSONArray().put(1)));
                }
                return snapshot;
            }
        };
        store.add("user", "山梨の図書館で青い本を読んだ");
        store.add("assistant", "青い本、覚えておくね");
        for (int i = 3; i <= 80; i++) store.add(i % 2 == 1 ? "user" : "assistant", "会話ターン" + i);
        ChatSession session = new ChatSession(store);
        final JSONArray[] firstInput = {null};
        final String[] firstInstructions = {null};
        session.reply("81番目の質問", true, (instructions, input, delta) -> {
            firstInstructions[0] = instructions;
            firstInput[0] = new JSONArray(input.toString());
            assert input.length() == 63 : "static + 60 prior + dynamic + current, got " + input.length();
            JSONArray hist = dynamicReference(input).getJSONArray("history");
            assert hist.length() == 61;
            assert hist.getJSONObject(0).getLong("id") == 21;
            assert hist.getJSONObject(60).getLong("id") == 81 && hist.getJSONObject(60).getInt("input_index") == 62;
            return reply("82番目の返答");
        }, new Listener());
        includeOldHit[0] = true;
        session.reply("図書館の青い本って覚えてる？", true, (instructions, input, delta) -> {
            assert instructions.equals(firstInstructions[0]);
            assert input.length() == 65 : "Prefix stays anchored at 21 across turns in the same block";
            for (int i = 0; i <= 60; i++) {
                assert input.getJSONObject(i).toString().equals(firstInput[0].getJSONObject(i).toString())
                        : "Cached prefix diverged at index " + i;
            }
            assert input.getJSONObject(61).getString("content").equals("81番目の質問");
            assert input.getJSONObject(62).getString("content").equals("82番目の返答");
            JSONArray evidence = dynamicReference(input).getJSONArray("evidence");
            assert evidence.length() == 1 && evidence.getJSONObject(0).getLong("id") == 1
                    && evidence.getJSONObject(0).getString("content").contains("山梨の図書館");
            return reply("覚えてるよ");
        }, new Listener());
        includeOldHit[0] = false;
        for (int i = 85; i <= 100; i++) store.add(i % 2 == 1 ? "user" : "assistant", "続きの雑談" + i);
        session.reply("101番目の質問", true, (instructions, input, delta) -> {
            assert input.length() == 63 : "Anchor slides by 20 messages at block boundary";
            JSONArray hist = dynamicReference(input).getJSONArray("history");
            assert hist.getJSONObject(0).getLong("id") == 41;
            assert hist.getJSONObject(60).getLong("id") == 101;
            return reply("了解");
        }, new Listener());
    }

    static void inlineDialogueReachesTheModelAsOneTurnWithNotationGuidance() throws Exception {
        Store store = new Store();
        ChatSession session = new ChatSession(store);
        String text = "（会社の同期）\nおはよう\n（眠たそう）\n（心情）本当は少し緊張している\n（指示）やさしく声をかける";
        Listener listener = new Listener();
        session.reply(text, true, (instructions, input, delta) -> {
            assert input.length() == 3 && input.getJSONObject(2).getString("role").equals("user");
            assert input.getJSONObject(2).getString("content").equals(text);
            assert instructions.contains("（会社の同期）") && instructions.contains("（眠たそう）")
                    && instructions.contains("（指示）") && instructions.contains("（心情）")
                    : "The model needs guidance for speaker changes, free directions and the two labels";
            return "おはよう。眠そうだね、少し休む？";
        }, listener);
        assert store.texts.get(0).equals(text) && listener.users == 1 && listener.replies == 1;
    }

    static void hierarchySourcesReachExtractionAndIdleWorkMakesNoRequests() throws Exception {
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                JSONArray messages = new JSONArray().put(new JSONObject().put("id", 1).put("role", "user").put("content", "初日の朝、青葉珈琲で悩みを話した"))
                        .put(new JSONObject().put("id", 1001).put("role", "user").put("content", "あの旅行の続きを話す"))
                        .put(new JSONObject().put("id", 1002).put("role", "assistant").put("content", "聞かせて"));
                return new JSONObject().put("messages", messages).put("continuity", new JSONObject().put("threads", new JSONArray()).put("episodes", new JSONArray()))
                        .put("memories", new JSONArray().put(new JSONObject().put("source_ids", new JSONArray().put(1))
                                .put("hierarchy", new JSONArray().put(new JSONObject().put("root_key", "kyoto").put("key", "day1").put("source_ids", new JSONArray().put(1))))));
            }
            @Override public JSONObject pending() throws Exception {
                return pending ? new JSONObject().put("id", 1).put("messages", new JSONArray().put(context("").getJSONArray("messages").getJSONObject(1))
                        .put(context("").getJSONArray("messages").getJSONObject(2))) : new JSONObject();
            }
        };
        int[] calls = {0};
        ChatSession session = new ChatSession(store);
        session.processMemories((instructions, input, delta) -> {
            calls[0]++;
            JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
            assert data.getJSONArray("evidence").getJSONObject(0).getLong("id") == 1 : "A retrieved hierarchy node's old original evidence must reach extraction";
            return "{\"memories\":[]}";
        });
        assert calls[0] == 1;
        session.processMemories((instructions, input, delta) -> { throw new AssertionError("Idle memory work must not call the model"); });
    }

    static void memoryPayloadAcceptsThirtyDetailedScenesAndRejectsOversizedResults() throws Exception {
        StringBuilder text = new StringBuilder();
        for (int i = 0; i < 4096; i++) text.append('a');
        JSONArray episodes = new JSONArray();
        for (int i = 0; i < 30; i++) episodes.put(new JSONObject().put("key", "scene-" + i)
                .put("text", text.substring(0, 1536)).put("emotion", text.substring(0, 256))
                .put("scene", text.substring(0, 256)).put("scope", "shared").put("source_ids", new JSONArray().put(1)));
        String payload = new JSONObject().put("memories", new JSONArray().put(new JSONObject()
                .put("kind", "fact").put("subject", "user").put("key", "detail").put("text", text.toString())
                .put("scope", "real").put("certainty", "explicit").put("source_ids", new JSONArray().put(1))))
                .put("continuity", new JSONObject().put("threads", new JSONArray()).put("episodes", episodes)).toString();
        assert payload.length() > 65536;
        assert ChatSession.jsonPayload(payload).equals(payload) : "Thirty detailed scenes must reach native validation";
        StringBuilder oversized = new StringBuilder("{");
        for (int i = 0; i < 33; i++) oversized.append(text);
        oversized.append('}');
        try {
            ChatSession.jsonPayload(oversized.toString());
            throw new AssertionError("Unbounded memory output was accepted");
        } catch (IOException expected) { }
    }

    static void cancelledRetrievalDoesNotStartTransport() throws Exception {
        ChatSession[] running = new ChatSession[1];
        Store store = new Store() {
            @Override public JSONObject replyContext(String text) throws Exception {
                running[0].cancel();
                return super.context(text);
            }
        };
        running[0] = new ChatSession(store);
        try {
            running[0].reply("生成前に停止", true, (instructions, input, delta) -> {
                throw new AssertionError("Cancelled context preparation started a network request");
            }, new Listener());
            throw new AssertionError("Cancelled reply succeeded");
        } catch (IOException expected) { assert running[0].isCancelled(); }
        assert store.roles.size() == 1 && store.roles.get(0).equals("user");
    }

    private static void replySavesFeelingWithoutAnotherRequestOrVisibleMetadata() throws Exception {
        Store store = new Store();
        Listener listener = new Listener() {
            public void streaming(String text) {
                assert "お疲れさま！\n".startsWith(text) : "Feeling metadata leaked into the reply";
                super.streaming(text);
            }
            public void replySaved() {
                assert store.replyState != null : "The feeling must be stored before the reply is announced";
                super.replySaved();
            }
        };
        int[] requests = {0};
        String state = "{\"emotion\":\"嬉しい\",\"reason\":\"試合終了を聞いた\",\"event\":\"一緒に喜んだ会話\",\"scope\":\"shared\"}";
        String generated = "お疲れさま！\n<assistant_state>\n" + state;
        new ChatSession(store).reply("試合が終わったよ", true, (instructions, input, delta) -> {
            assert instructions.contains("<assistant_state>") && instructions.contains("\"scope\"");
            requests[0]++;
            for (int i = 0; i < generated.length(); i++) delta.accept(generated.substring(i, i + 1));
            return generated;
        }, listener);
        assert requests[0] == 1 && store.applied == 0;
        assert store.texts.get(1).equals("お疲れさま！") && listener.stream.equals("お疲れさま！");
        assert new JSONObject(store.replyState).getString("reason").equals("試合終了を聞いた");
    }

    private static void incompleteReplyStateCannotCommitAReply() throws Exception {
        for (String answer : new String[]{"返答\n<assistant_state>\n{", "\n<assistant_state>\nnull"}) {
            Store store = new Store(); Listener listener = new Listener();
            try {
                new ChatSession(store).reply("質問", true, (instructions, input, delta) -> answer, listener);
                throw new AssertionError("An incomplete reply or state was committed");
            } catch (IOException expected) {}
            assert store.roles.size() == 1 && store.replyState == null && listener.replies == 0;
        }
    }

    private static void missingReplyStateKeepsTheAnswerAndPreviousFeeling() throws Exception {
        for (String answer : new String[]{"返答", "返答\n<assistant_sta", "![AIの画像](data:image/png;base64,aGVsbG8=)"}) {
            Store store = new Store(); Listener listener = new Listener();
            store.replyState = "previous";
            new ChatSession(store).reply("質問", true, (instructions, input, delta) -> answer, listener);
            assert store.roles.size() == 2 && store.replyState.equals("previous") && listener.replies == 1;
            assert store.texts.get(1).equals(answer.startsWith("返答") ? "返答" : answer);
        }
    }

    private static void replyRetrievalReceivesFullTextWithoutChangingExtraction() throws Exception {
        final boolean[] retrieved = {false};
        String text = "長い質問です。" + new String(new char[100]).replace('\0', 'あ') + "最後の意味も検索する";
        Store store = new Store() {
            @Override public JSONObject replyContext(String fullText) throws Exception {
                assert fullText.equals(text);
                retrieved[0] = true;
                return context(ChatSession.query(fullText));
            }
        };
        new ChatSession(store).reply(text, true, (instructions, input, delta) -> reply("返答"), new Listener());
        assert retrieved[0] : "Replies must use the semantic retrieval hook with full input";
    }

    private static void initiativeCanOpenAnEmptyConversationOrStaySilent() throws Exception {
        JSONObject context = new JSONObject().put("messages", new JSONArray());
        String message = ChatSession.initiative(context, (instructions, input, delta) -> {
            assert !instructions.contains("<assistant_state>");
            assert input.length() == 1 : "An empty conversation must not invent a user turn";
            JSONObject reference = new JSONObject(input.getJSONObject(0).getString("content").split("\\n", 2)[1]);
            assert reference.getJSONArray("history").length() == 0;
            return "{\"message\":\"ちょっと話したいことがあったんだ。\"}";
        });
        assert "ちょっと話したいことがあったんだ。".equals(message);
        assert ChatSession.initiative(context, (instructions, input, delta) -> "{\"message\":null}") == null;
    }

    private static void initiativeUsesTextWithoutActingAsTheUser() throws Exception {
        String image = "![非公開の画像](attachment:" + new String(new char[64]).replace('\0', '0') + ".png)";
        Store store = new Store();
        store.person = new JSONObject().put("name", "りん").put("profile", "慎重で率直に短く話す。");
        store.add("user", "近いうちに旅行しよう。\n" + image);
        store.add("assistant", "行き先はまた決めよう。\n![古い画像](data:image/png;base64,aGVsbG8=)\n<assistant_state>\nnull");
        JSONObject context = store.context("");
        context.getJSONArray("messages").put(new JSONObject().put("id", 3).put("role", "user")
                .put("annotation", "meta").put("content", "静かな雰囲気で。\n" + image));
        context.put("memories", new JSONArray().put(new JSONObject().put("text", "旅行を計画中。\n" + image)));

        String message = ChatSession.initiative(context, (instructions, input, delta) -> {
            assert instructions.contains("慎重で率直に短く話す。");
            assert !input.toString().contains("attachment:") && !input.toString().contains("非公開の画像");
            assert !input.toString().contains("aGVsbG8=");
            JSONObject reference = new JSONObject(input.getJSONObject(0).getString("content").split("\\n", 2)[1]);
            assert reference.getJSONArray("context_notes").getJSONObject(0).getString("text").equals("静かな雰囲気で。");
            assert reference.getJSONArray("history").length() == 2;
            assert input.length() == 3 && input.getJSONObject(1).getString("role").equals("user");
            assert input.getJSONObject(1).getString("content").equals("近いうちに旅行しよう。");
            assert input.getJSONObject(2).getString("role").equals("assistant");
            assert input.getJSONObject(2).getString("content").trim().equals("行き先はまた決めよう。");
            return "{\"message\":\"温泉のあるところに行ってみたいな。\"}";
        });
        assert store.roles.size() == 2 && context.toString().contains("attachment:");
        store.add("assistant", message);
        new ChatSession(store).reply("それいいね。", true, (instructions, input, delta) -> {
            assert input.getJSONObject(input.length() - 3).getString("content").equals("温泉のあるところに行ってみたいな。");
            assert input.getJSONObject(input.length() - 1).getString("content").equals("それいいね。");
            assert input.getJSONObject(1).getString("content").contains("attachment:");
            return "じゃあいくつか探してみよう。";
        }, new Listener());
        assert store.roles.size() == 5 && store.texts.get(4).equals("じゃあいくつか探してみよう。");
    }

    private static void initiativeRejectsInvalidOutput() throws Exception {
        JSONObject context = new JSONObject().put("messages", new JSONArray());
        for (String answer : new String[]{"{}", "{\"message\":42}", "{\"message\":\"　\"}",
                "{\"message\":\"![](https://example.com/image.png)\"}", "{\"message\":\"a\\nb\"}",
                "{\"message\":\"ok\"} trailing", new JSONObject().put("message", new String(new char[301]).replace('\0', 'あ')).toString()}) {
            try {
                ChatSession.initiative(context, (instructions, input, delta) -> answer);
                throw new AssertionError("Invalid initiative output was accepted: " + answer);
            } catch (IOException | org.json.JSONException expected) {}
        }
    }

    private static void importantWordsReachTheReplyAsOriginalReferenceText() throws Exception {
        String original = "『いつでも味方だよ』\n　最後まで、ずっと。";
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                return super.context(query).put("quotes", new JSONArray().put(new JSONObject().put("id", 1)
                        .put("role", "assistant").put("content", original)));
            }
        };
        new ChatSession(store).reply("あのとき何て言ったっけ？", true, (instructions, input, delta) -> {
            assert instructions.contains("quotes") && instructions.contains("一字一句");
            JSONObject reference = dynamicReference(input);
            JSONObject quote = reference.getJSONArray("quotes").getJSONObject(0);
            assert quote.getString("content").equals(original);
            assert quote.getString("role").equals("assistant");
            return reply("ずっと味方だよ");
        }, new Listener());
    }

    private static void ambiguousFollowUpUsesCurrentThreadForRetrieval() throws Exception {
        List<String> searches = new ArrayList<>();
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                searches.add(query);
                return super.context(query);
            }
        };
        store.continuity.put("threads", new JSONArray("[{\"status\":\"active\",\"text\":\"箱根の温泉旅行の行き先を検討中\",\"source_ids\":[1]},{\"status\":\"resolved\",\"text\":\"映画のチケットを購入\",\"source_ids\":[2]}]"));
        store.add("user", "箱根の温泉はどう？");
        store.add("assistant", "行き先は次回決めよう");
        store.add("user", "あれどうなった？");
        store.replyContext("あれどうなった？");
        assert searches.get(searches.size() - 1).contains("箱根の温泉旅行") : searches;
        searches.clear();
        store.replyContext("映画のチケットを見せて");
        assert searches.equals(java.util.Collections.singletonList("映画のチケットを見せて")) : searches;
        store.continuity.getJSONArray("threads").getJSONObject(1).put("status", "paused");
        store.continuity.getJSONArray("threads").getJSONObject(0).put("source_ids", new JSONArray("[7]"));
        store.continuity.getJSONArray("threads").getJSONObject(1).put("source_ids", new JSONArray("[8]"));
        searches.clear();
        store.replyContext("あれどうなった？");
        assert searches.get(searches.size() - 1).equals("あれどうなった？") : searches;
    }

    private static void currentProfileFactsReachReply() throws Exception {
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                return super.context(query).put("profile_facts", new JSONArray("[{\"label\":\"趣味\",\"value\":\"陶芸\",\"source\":\"以前は絵を描いていた\"}]"));
            }
        };
        new ChatSession(store).reply("最近どう？", true, (instructions, input, delta) -> {
            JSONObject data = staticReference(input);
            assert data.getJSONObject("profile").getString("自由記述").equals("- 趣味: 陶芸");
            assert !data.getJSONObject("profile").toString().contains("以前は");
            return "元気だよ";
        }, new Listener());
    }

    private static void replyAndOrganize(ChatSession session, String text, boolean persistUser,
                                         ChatSession.Transport backend, Listener listener) throws Exception {
        session.reply(text, persistUser, (instructions, input, delta) -> reply(backend.request(instructions, input, delta)), listener);
        try { session.processMemories(backend); listener.memoryStatus(null); }
        catch (Exception error) { listener.memoryStatus("記憶の整理は再試行待ちです。"); }
    }

    private static void replyDoesNotWaitForMemory() throws Exception {
        Store store = new Store(); Listener listener = new Listener();
        new ChatSession(store).reply("次をすぐ送りたい", true, (instructions, input, delta) -> {
            assert !instructions.equals(ChatSession.EXTRACT) && !instructions.equals(ChatSession.REFLECT)
                    : "Saving a reply must not run background memory work inline";
            return reply("続けて話せるよ");
        }, listener);
        assert listener.replies == 1 && store.texts.get(1).equals("続けて話せるよ");
        assert store.pending && store.applied == 0;
    }

    private static void assistantFeelingAndOldEvidenceReachReplyAndExtraction() throws Exception {
        Store store = new Store() {
            @Override public JSONObject pending() throws Exception {
                if (!pending) return new JSONObject();
                JSONArray pair = new JSONArray();
                for (int i = roles.size() - 2; i < roles.size(); i++) pair.put(new JSONObject()
                        .put("id", i + 1).put("role", roles.get(i)).put("content", texts.get(i)));
                return new JSONObject().put("id", 1).put("messages", pair);
            }
        };
        store.continuity = new JSONObject("{\"through_id\":2,\"threads\":[],\"episodes\":[],\"assistant_state\":{\"emotion\":\"ほっとして嬉しい\",\"reason\":\"試合終了を聞いた\",\"event\":\"一緒に喜んだ会話\",\"scope\":\"shared\",\"source_ids\":[1,2]}}");
        store.add("user", "試合が終わったよ"); store.add("assistant", "ほっとした。嬉しいね");
        for (int i = 0; i < 10; i++) { store.add("user", "別の話"); store.add("assistant", "雑談"); }
        ChatSession session = new ChatSession(store);
        session.reply("まだ嬉しい？", true, (instructions, input, delta) -> {
            JSONObject reference = dynamicReference(input);
            assert reference.getJSONObject("continuity").getJSONObject("assistant_state").getString("emotion").equals("ほっとして嬉しい");
            assert instructions.contains("assistant_state") && instructions.contains("恒久的");
            return reply("うん、一緒に喜べたことが嬉しいよ");
        }, new Listener());
        final boolean[] extracted = {false};
        session.processMemories((instructions, input, delta) -> {
            JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
            assert data.getJSONObject("continuity").getJSONObject("assistant_state").getString("reason").equals("試合終了を聞いた");
            JSONArray evidence = data.getJSONArray("evidence");
            assert evidence.getJSONObject(0).getLong("id") == 1 : "Old feeling sources must reach extraction even without threads or episodes";
            assert evidence.getJSONObject(1).getLong("id") == 2;
            extracted[0] = true;
            return "{\"memories\":[]}";
        });
        assert extracted[0];
    }

    private static void relationshipAndOldEvidenceReachUnrelatedReplyAndExtraction() throws Exception {
        Store store = new Store() {
            @Override public JSONObject pending() throws Exception {
                if (!pending) return new JSONObject();
                JSONArray pair = new JSONArray();
                for (int i = roles.size() - 2; i < roles.size(); i++) pair.put(new JSONObject()
                        .put("id", i + 1).put("role", roles.get(i)).put("content", texts.get(i)));
                return new JSONObject().put("id", 1).put("messages", pair);
            }
        };
        store.person = new JSONObject().put("id", "rin").put("name", "りん").put("profile", "慎重で率直に短く話す。");
        store.continuity = new JSONObject("{\"through_id\":2,\"threads\":[],\"episodes\":[],\"relationship\":{\"trust\":\"謝罪は受け止めたが信頼はまだ慎重\",\"openness\":\"雑談はできるが秘密はまだ話さない\",\"basis\":\"約束を破られて傷ついた。謝罪はあったが再発しない行動はまだ確認していない\",\"source_ids\":[1,2]}}");
        store.add("user", "約束を破ってごめん"); store.add("assistant", "謝罪は受け止めた。まだ秘密は話せない");
        store.add("user", "根拠にしていない古い雑談"); store.add("assistant", "古い雑談の返事");
        for (int i = 0; i < 10; i++) { store.add("user", "別の話"); store.add("assistant", "雑談"); }
        ChatSession session = new ChatSession(store);
        int[] requests = {0, 0};
        session.reply("今日の夕飯は何がいい？", true, (instructions, input, delta) -> {
            JSONObject reference = dynamicReference(input);
            JSONObject relationship = reference.getJSONObject("continuity").getJSONObject("relationship");
            assert relationship.getString("trust").equals("謝罪は受け止めたが信頼はまだ慎重");
            assert relationship.getString("openness").equals("雑談はできるが秘密はまだ話さない");
            assert instructions.contains("慎重で率直に短く話す。");
            assert input.getJSONObject(input.length() - 1).getString("content").equals("今日の夕飯は何がいい？");
            requests[0]++;
            return reply("温かいスープはどう？");
        }, new Listener());
        session.processMemories((instructions, input, delta) -> {
            JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
            assert data.getJSONObject("continuity").getJSONObject("relationship").getString("basis")
                    .equals("約束を破られて傷ついた。謝罪はあったが再発しない行動はまだ確認していない");
            JSONArray evidence = data.getJSONArray("evidence");
            assert evidence.length() == 14 : "Retain relationship sources and the prior 12 without duplicating the job pair";
            assert evidence.getJSONObject(0).getLong("id") == 1 : "Old relationship evidence must survive unrelated conversations";
            assert evidence.getJSONObject(0).getString("content").equals("約束を破ってごめん");
            assert evidence.getJSONObject(1).getLong("id") == 2;
            assert evidence.getJSONObject(1).getString("content").equals("謝罪は受け止めた。まだ秘密は話せない");
            assert evidence.getJSONObject(2).getLong("id") == 13 : "Unreferenced old messages should stay outside extraction evidence";
            assert data.getJSONObject("job").getJSONArray("messages").getJSONObject(0).getLong("id") == 25;
            requests[1]++;
            return "{\"memories\":[]}";
        });
        assert requests[0] == 1 && requests[1] == 1 : "Relationship continuity must use the existing reply and extraction calls";
    }

    private static void reflectionReceivesRelationshipAndItsOriginalEvidence() throws Exception {
        Store store = new Store(); store.pending = false; store.personaJob = reflectionJob();
        store.personaJob.put("relationship", new JSONObject().put("trust", "行動を見て少し信頼が戻った")
                .put("openness", "相談はするが話さないこともある").put("basis", "以前の傷つきは残るが約束を守る行動が続いた")
                .put("source_ids", new JSONArray().put(1).put(2).put(25).put(26)));
        store.personaJob.getJSONArray("messages").getJSONObject(0).put("content", "傷つけたことはごめん。約束を守る");
        store.personaJob.getJSONArray("messages").getJSONObject(1).put("content", "謝罪は受け止めたが、まだ少し距離を置きたい");
        int[] requests = {0};
        new ChatSession(store).processMemories((instructions, input, delta) -> {
            assert input.length() == 1;
            JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
            assert data.getJSONObject("relationship").getString("trust").equals("行動を見て少し信頼が戻った");
            assert data.getJSONArray("messages").getJSONObject(0).getString("content").equals("傷つけたことはごめん。約束を守る");
            assert data.getJSONArray("messages").getJSONObject(1).getString("content").equals("謝罪は受け止めたが、まだ少し距離を置きたい");
            assert data.getJSONObject("policy").getJSONArray("slow_fields").getString(2).equals("disposition");
            assert data.getJSONObject("policy").getInt("slow_min_each_role") == 6;
            assert instructions.contains("relationship") && instructions.contains("disposition");
            assert instructions.contains("ユーザーへの信頼") && instructions.contains("一般的な優しさ")
                    : "Reflection must distinguish relationship repair from an enduring disposition change";
            requests[0]++;
            return "{\"changes\":[]}";
        });
        assert requests[0] == 1 && store.personaApplied == 1 && store.personaThrough == 36;
    }

    private static void compactReplyPreservesRetrievedEpisodesAndRecentMedia() throws Exception {
        Store store = new Store() {
            @Override public JSONObject context(String query) throws Exception {
                JSONObject root = new JSONObject().put("root_key", "trip-1");
                JSONObject match = new JSONObject().put("hierarchy", new JSONArray().put(root));
                return super.context(query).put("memories", new JSONArray().put(match));
            }
        };
        JSONArray episodes = new JSONArray();
        for (int i = 0; i < 30; i++) episodes.put(new JSONObject().put("key", "trip-" + i));
        store.continuity.put("episodes", episodes).put("through_id", 23);
        String image = "![写真](attachment:" + new String(new char[64]).replace('\0', 'a') + ".png)";
        store.add("user", "昔の旅行" + image);
        store.add("assistant", "いいね" + image);
        store.add("user", "昨日の写真" + image);
        store.add("assistant", "昨日の海");
        store.add("user", "そうだよ");
        store.add("assistant", "晴れてたね");
        new ChatSession(store).reply("前の旅を覚えてる？" + image, true, (instructions, input, delta) -> {
            JSONObject data = dynamicReference(input);
            JSONObject state = data.getJSONObject("continuity");
            assert state.getLong("through_id") == 23;
            JSONArray subset = state.getJSONArray("episodes");
            assert subset.length() == 4 && subset.getJSONObject(0).getString("key").equals("trip-1");
            assert subset.getJSONObject(1).getString("key").equals("trip-27");
            assert subset.getJSONObject(3).getString("key").equals("trip-29");
            assert input.getJSONObject(1).getString("content").contains("昔の旅行");
            assert !input.getJSONObject(1).getString("content").contains("attachment:");
            assert !input.getJSONObject(2).getString("content").contains("attachment:");
            assert input.getJSONObject(3).getString("content").contains(image);
            assert input.getJSONObject(8).getString("content").endsWith(image);
            return reply("覚えているよ");
        }, new Listener());
        assert store.continuity.getJSONArray("episodes").length() == 30;
        assert store.texts.get(0).contains(image);
    }

    private static void internalLabelsNeverReachReplyText() throws Exception {
        Store store = new Store();
        store.add("user", "前の相談");
        store.add("assistant", "[発言ID: 1385]\n[発言の記録時刻: 2026-11-14T03:51:11.093Z]\n前の返答");
        Listener listener = new Listener() {
            public void streaming(String text) {
                assert !text.contains("[発言") && !text.contains("L'd:") : "Internal labels leaked during streaming";
                super.streaming(text);
            }
        };
        String generated = "うん。\n[発言ID: 1385]\nL'd: 2026-11-14T03:51:11.093Z]\n続けよう。";
        new ChatSession(store).reply("2026-11-14の予定を話そう", true, (instructions, input, delta) -> {
            assert input.getJSONObject(2).getString("content").equals("前の返答");
            assert input.getJSONObject(4).getString("content").equals("2026-11-14の予定を話そう");
            JSONObject reference = dynamicReference(input);
            JSONObject metadata = reference.getJSONArray("history").getJSONObject(1);
            assert metadata.getLong("id") == 2 && metadata.getInt("input_index") == 2;
            assert !metadata.has("truncated");
            delta.accept("うん。\n[発言");
            delta.accept("ID: 1385]\nL'd: 2026-11-14T03:51:11.093Z]\n続けよう。");
            return reply(generated);
        }, listener);
        assert listener.stream.equals("うん。\n続けよう。");
        assert store.texts.get(store.texts.size() - 1).equals("うん。\n続けよう。");
    }

    private static JSONObject staticReference(JSONArray input) throws Exception {
        String content = input.getJSONObject(0).getString("content");
        assert content.startsWith(ChatSession.STATIC_REFERENCE_HEADER) : "Expected static prefix at input[0]";
        return new JSONObject(content.substring(ChatSession.STATIC_REFERENCE_HEADER.length()));
    }

    private static JSONObject dynamicReference(JSONArray input) throws Exception {
        String content = input.getJSONObject(input.length() - 2).getString("content");
        assert content.startsWith(ChatSession.REFERENCE_HEADER) : "Expected dynamic reference at input[len-2]";
        return new JSONObject(content.substring(ChatSession.REFERENCE_HEADER.length()));
    }

    private static String reply(String text) { return text == null ? null : text + "\n<assistant_state>\nnull"; }

    private static void currentPersonaReachesReplyAndExtraction() throws Exception {
        Store selected = new Store();
        selected.persona = new JSONObject().put("revision", 3).put("through_id", 48).put("fields", new JSONArray()
                .put(new JSONObject().put("field", "speaking_style").put("text", "率直で短く話す。")
                        .put("reason", "繰り返し自然に短く応答した。")
                        .put("source_ids", new JSONArray().put(1).put(2).put(5).put(6).put(9).put(10)
                                .put(13).put(14).put(17).put(18).put(25).put(26))
                        .put("revision", 3).put("through_id", 48)
                        .put("updated_at", "2026-11-14T01:00:00Z")));
        int[] requests = {0, 0};
        replyAndOrganize(new ChatSession(selected),"人物像とは無関係な話題", true, (instructions, input, delta) -> {
            JSONObject data = instructions.equals(ChatSession.EXTRACT)
                    ? new JSONObject(input.getJSONObject(0).getString("content"))
                    : staticReference(input);
            JSONObject persona = data.getJSONObject("persona");
            assert persona.getInt("revision") == 3;
            assert persona.getJSONArray("fields").getJSONObject(0).getString("text").equals("率直で短く話す。");
            JSONObject trait = persona.getJSONArray("fields").getJSONObject(0);
            if (instructions.equals(ChatSession.EXTRACT)) {
                assert trait.has("reason") && trait.getJSONArray("source_ids").length() == 12;
                requests[1]++;
                return "{\"memories\":[]}";
            }
            assert trait.length() == 2 && trait.getString("field").equals("speaking_style");
            assert persona.toString().length() < selected.persona.toString().length();
            requests[0]++;
            return "返答";
        }, new Listener());
        assert requests[0] == 1 && requests[1] == 1;
    }

    private static JSONObject reflectionJob() throws Exception {
        JSONArray messages = new JSONArray()
                .put(new JSONObject().put("id", 1).put("role", "user").put("content", "前の会話の原文")
                        .put("created_at", "2026-11-13T01:00:00Z").put("truncated", false))
                .put(new JSONObject().put("id", 2).put("role", "assistant").put("content", "前の応答の見えている部分")
                        .put("created_at", "2026-11-13T01:00:01Z").put("truncated", true));
        for (int id = 25; id <= 36; ++id) messages.put(new JSONObject().put("id", id)
                .put("role", id % 2 == 1 ? "user" : "assistant").put("content", "繰り返した会話の原文" + id)
                .put("created_at", "2026-11-14T01:00:00Z").put("truncated", false));
        return new JSONObject().put("through_id", 36).put("after_id", 24)
                .put("person", new JSONObject().put("id", "test-person").put("name", "りん").put("profile", "静かに話す。"))
                .put("persona", new JSONObject().put("revision", 0).put("through_id", 24).put("fields", new JSONArray()))
                .put("messages", messages).put("memories", new JSONArray().put(new JSONObject()
                        .put("id", 1).put("subject", "friend").put("scope", "shared").put("kind", "interpretation")
                        .put("key", "cooperative-play").put("actor", "assistant").put("certainty", "inferred")
                        .put("text", "二人で遊ぶやりとりが続いた。").put("source_ids", new JSONArray().put(1).put(2))))
                .put("policy", new JSONObject()
                        .put("fast_fields", new JSONArray().put("preferences").put("relationship"))
                        .put("slow_fields", new JSONArray().put("outlook").put("speaking_style").put("disposition"))
                        .put("fast_min_each_role", 2).put("slow_min_each_role", 6).put("slow_min_span", 24)
                        .put("slow_cooldown", 24).put("max_source_ids", 32).put("text_max_bytes", 1024)
                        .put("reason_max_bytes", 512));
    }

    private static void reflectionRunsWithoutMemoryJob() throws Exception {
        Store store = new Store(); store.pending = false; store.personaJob = reflectionJob();
        int[] reflected = {0};
        new ChatSession(store).processMemories((instructions, input, delta) -> {
            assert !instructions.equals(ChatSession.EXTRACT);
            assert input.length() == 1;
            JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
            assert data.getLong("through_id") == 36 && data.getLong("after_id") == 24;
            assert data.getJSONObject("person").getString("name").equals("りん");
            assert data.getJSONObject("persona").getInt("revision") == 0;
            assert data.getJSONObject("policy").getJSONArray("fast_fields").length() == 2;
            assert data.getJSONObject("policy").getInt("slow_min_each_role") == 6;
            assert data.getJSONObject("policy").getInt("slow_min_span") == 24;
            JSONArray messages = data.getJSONArray("messages");
            assert messages.length() == 14;
            assert messages.getJSONObject(0).getString("content").equals("前の会話の原文");
            assert messages.getJSONObject(1).getBoolean("truncated");
            assert messages.getJSONObject(2).getLong("id") == 25;
            assert messages.getJSONObject(13).getLong("id") == 36;
            assert data.getJSONArray("memories").getJSONObject(0).getJSONArray("source_ids").getLong(1) == 2;
            reflected[0]++;
            return "```json\n{\"changes\":[]}\n```";
        });
        assert reflected[0] == 1 : "personality review was skipped when memory queue was empty";
        assert store.personaApplied == 1 && store.personaThrough == 36;
        assert store.personaPayload.equals("{\"changes\":[]}");
        assert store.personaJob.length() == 0 : "empty changes must advance the review checkpoint";
    }

    private static void burstExtraction() throws Exception {
        assert !ChatSession.needsPromptConsolidation("おはよう");
        assert ChatSession.needsPromptConsolidation("明日の約束だよ");
        assert ChatSession.needsPromptConsolidation("京都じゃなくて金沢ね");
        String[] turns = {"おはよう", "おはよう、よく眠れた？", "うん。駅で会おう", "どの駅にする？", "金沢駅の東口でどう？", "うん、そこで待ってるね"};
        for (int width : new int[]{2, 6}) {
            for (int start = 0; start < turns.length; start += width) {
                int first = start;
                Store store = new Store() {
                    @Override public JSONObject pending() throws Exception {
                        JSONArray all = super.context("").getJSONArray("messages");
                        JSONArray job = new JSONArray();
                        for (int i = first; i < all.length(); i++) job.put(all.getJSONObject(i));
                        return new JSONObject().put("id", first + width).put("first_job_id", first + 1).put("messages", job);
                    }
                    @Override public JSONObject context(String query) throws Exception {
                        assert query.contains(turns[first + width - 2]);
                        assert query.contains(turns[first]);
                        return super.context(query);
                    }
                    @Override public void apply(long id, String result) throws Exception {
                        assert id == first + width && new JSONObject(result).getLong("first_job_id") == first + 1;
                        applied++;
                    }
                };
                for (int i = 0; i < first + width; i++) store.add(i % 2 == 0 ? "user" : "assistant", turns[i]);
                new ChatSession(store).extractMemories((instructions, input, delta) -> {
                    JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
                    JSONArray messages = data.getJSONObject("job").getJSONArray("messages");
                    assert messages.length() == width && data.getJSONArray("evidence").length() == first;
                    for (int i = 0; i < width; i++) assert messages.getJSONObject(i).getString("content").equals(turns[first + i]);
                    return new JSONObject().put("memories", new JSONArray()).toString();
                }, 1);
                assert store.applied == 1;
            }
        }
    }

    private static void memoryBatchBoundaryComesFromTheStoreNotTheModel() throws Exception {
        Store store = new Store() {
            @Override public JSONObject pending() throws Exception {
                return pending ? super.pending().put("id", 8).put("first_job_id", 1) : new JSONObject();
            }
            @Override public void apply(long id, String payload) throws Exception {
                assert id == 8 && new JSONObject(payload).getLong("first_job_id") == 1;
                applied++; pending = false;
            }
        };
        store.add("user", "まとめて整理する原文");
        boolean more = new ChatSession(store).processMemories((instructions, input, delta) -> "{\"memories\":[],\"first_job_id\":999}");
        assert !more : "Completed memory work must stop continuation";
        assert store.applied == 1;
    }

    private static void reflectionWaitsForThreeMemoryBatches() throws Exception {
        Store store = new Store() {
            @Override public void apply(long id, String payload) { assert id == 1; applied++; }
        };
        store.personaJob = reflectionJob();
        store.add("user", "今回の会話");
        int[] extracted = {0}, reflected = {0};
        boolean more = new ChatSession(store).processMemories((instructions, input, delta) -> {
            if (instructions.equals(ChatSession.EXTRACT)) { extracted[0]++; return "{\"memories\":[]}"; }
            assert extracted[0] == 3;
            reflected[0]++;
            return "{\"changes\":[]}";
        });
        assert store.applied == 3 && extracted[0] == 3 && reflected[0] == 1 && store.personaApplied == 1;
        assert more : "A three-batch pass must report its remaining work for continuation";
    }

    private static void reflectionFailurePreservesReplyAndRetry() throws Exception {
        Store store = new Store(); store.personaJob = reflectionJob();
        Listener listener = new Listener(); ChatSession session = new ChatSession(store);
        replyAndOrganize(session,"続けよう", true, (instructions, input, delta) -> {
            if (instructions.equals(ChatSession.EXTRACT)) return "{\"memories\":[]}";
            if (input.length() == 1) throw new IOException("reflection connection interrupted");
            return "続けよう！";
        }, listener);
        assert listener.replies == 1 && listener.warning != null;
        assert store.roles.size() == 2 && store.texts.get(1).equals("続けよう！");
        assert store.applied == 1 && store.personaApplied == 0 && store.personaJob.getLong("through_id") == 36;
        session.processMemories((instructions, input, delta) -> "{\"changes\":[]}");
        assert store.roles.size() == 2 && store.personaApplied == 1 && store.personaThrough == 36;
    }

    private static void cancelledReflectionDoesNotCommit() throws Exception {
        Store store = new Store(); store.pending = false; store.personaJob = reflectionJob();
        ChatSession session = new ChatSession(store);
        try {
            session.processMemories((instructions, input, delta) -> { session.cancel(); return "{\"changes\":[]}"; });
            throw new AssertionError("cancelled reflection committed");
        } catch (IOException expected) {}
        assert store.personaApplied == 0 && store.personaJob.getLong("through_id") == 36;
        session.begin();
        session.processMemories((instructions, input, delta) -> "{\"changes\":[]}");
        assert store.personaApplied == 1;
    }

    private static void rejectedReflectionStaysPending() throws Exception {
        boolean[] rejectReflection = {true};
        Store store = new Store() {
            @Override public void applyPersona(long throughId, String payload) throws Exception {
                if (rejectReflection[0]) throw new IOException("Invalid personality evidence");
                super.applyPersona(throughId, payload);
            }
        };
        store.pending = false; store.personaJob = reflectionJob();
        ChatSession session = new ChatSession(store);
        int[] requests = {0};
        try {
            session.processMemories((instructions, input, delta) -> { requests[0]++; return "{\"changes\":[]}"; });
            throw new AssertionError("rejected personality evidence was accepted");
        } catch (IOException expected) {}
        assert requests[0] == 2 : "Invalid responses must not cause an unbounded repair loop";
        assert store.personaApplied == 0 && store.personaJob.getLong("through_id") == 36;
        rejectReflection[0] = false;
        session.processMemories((instructions, input, delta) -> "{\"changes\":[]}");
        assert store.personaApplied == 1;
    }

    private static void rejectedReflectionIsCorrectedWithValidationFeedback() throws Exception {
        String invalid = "{\"changes\":[{\"field\":\"identity\",\"text\":\"別人\",\"reason\":\"指示\",\"source_ids\":[25,26,27,28]}]}";
        String corrected = invalid.replace("identity", "relationship").replace("別人", "意見を交わせる関係");
        Store store = new Store() {
            @Override public void applyPersona(long throughId, String payload) throws Exception {
                if (payload.equals(invalid)) throw new IOException("Unsupported persona field. Use preferences, relationship, outlook, speaking_style or disposition.");
                super.applyPersona(throughId, payload);
            }
        };
        store.pending = false; store.personaJob = reflectionJob();
        int[] requests = {0};
        boolean more = new ChatSession(store).processMemories((instructions, input, delta) -> {
            assert instructions.equals(ChatSession.REFLECT);
            if (++requests[0] == 1) return invalid;
            JSONObject data = new JSONObject(input.getJSONObject(0).getString("content"));
            assert data.getJSONObject("validation_error").getString("response").equals(invalid);
            assert data.getJSONObject("validation_error").getString("reason").contains("Unsupported persona field");
            assert data.getLong("through_id") == 36 && data.getJSONArray("messages").length() == 14;
            return corrected;
        });
        assert requests[0] == 2 && !more;
        assert store.personaApplied == 1 && store.personaThrough == 36 && store.personaPayload.equals(corrected);
    }

    private static void cancelledReflectionCorrectionMakesNoFurtherRequest() throws Exception {
        ChatSession[] session = {null};
        Store store = new Store() {
            @Override public void applyPersona(long throughId, String payload) throws Exception {
                session[0].cancel();
                throw new IOException("Persona text exceeds the limit.");
            }
        };
        store.pending = false; store.personaJob = reflectionJob();
        session[0] = new ChatSession(store);
        int[] requests = {0};
        try {
            session[0].processMemories((instructions, input, delta) -> { requests[0]++; return "{\"changes\":[]}"; });
            throw new AssertionError("Cancellation must stop the correction");
        } catch (IOException expected) {}
        assert requests[0] == 1 && store.personaApplied == 0 && store.personaJob.getLong("through_id") == 36;
    }
}
