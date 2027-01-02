package session

import db "../../core"
import "core:encoding/json"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"

TEST_PERSON :: `{"person_id":"11111111-1111-4111-8111-111111111111","name":"葵","profile":"一人称は私。静かに短く話す。","source_md":"hello","source_sha256":"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824","seeds":[]}`
TEST_SEED :: `{"memories":[{"kind":"event","actor":"user","subject":"quote","key":"夏祭りの花火","text":"夏祭りに残した大切な言葉","scope":"shared","certainty":"explicit","source_ids":[1]},{"kind":"promise","actor":"assistant","subject":"friend","key":"夏祭りの約束","text":"来年も夏祭りを一緒に見よう","scope":"shared","certainty":"explicit","status":"active","source_ids":[2]}],"continuity_delta":{"threads":[{"key":"夏祭り","status":"paused","text":"夏祭りの宿は駅前と露天の順で候補。予算待ち。","source_ids":[1,2]}]}}`
TEST_STATE :: `{"emotion":"嬉しい","reason":"思い出を話せた","event":"花火の会話","scope":"shared"}`

Test_Backend :: struct {
    t: ^testing.T,
    response: string,
    streamed: strings.Builder,
    stream_limit, calls: int,
    current: string,
    attachment_text: string,
    inspect_prompt, inspect_extraction: bool,
}

record_delta :: proc(delta: string, data: rawptr) {
    fixture := (^Test_Backend)(data)
    testing.expect(fixture.t, utf8.valid_string(delta), "Each visible delta must be valid UTF-8.")
    testing.expect(fixture.t, !strings.contains(delta, "<assistant_state>"))
    strings.write_string(&fixture.streamed, delta)
}

fixture_request :: proc(instructions, input_json: string, on_delta: Emit, data: rawptr) -> (string, string) {
    fixture := (^Test_Backend)(data)
    fixture.calls += 1
    // Reading another core result invalidates the previous borrowed buffer and
    // approximates another daemon request arriving while the provider runs.
    assert(db.conversation_context_semantic("別件", "[]") != nil)
    parsed, error := json.parse(input_json, .JSON, true)
    assert(error == nil)
    defer json.destroy_value(parsed)
    input := parsed.(json.Array)
    if fixture.attachment_text != "" {
        previous := input[len(input)-3].(json.Object)
        ref_slot := input[len(input)-2].(json.Object)
        current := input[len(input)-1].(json.Object)
        parts := current["content"].(json.Array)
        testing.expect_value(fixture.t, string_field(previous, "role"), "assistant")
        testing.expect(fixture.t, strings.has_prefix(string_field(ref_slot, "content"), REFERENCE_HEADER))
        testing.expect_value(fixture.t, string_field(current, "role"), "user")
        testing.expect_value(fixture.t, string_field(parts[len(parts)-1].(json.Object), "text"), fixture.attachment_text)
    }
    if fixture.inspect_prompt {
        testing.expect(fixture.t, strings.contains(instructions, "source_ids"))
        testing.expect_value(fixture.t, string_field(input[len(input)-1].(json.Object), "content"), fixture.current)
        static_text := string_field(input[0].(json.Object), "content")
        testing.expect(fixture.t, strings.has_prefix(static_text, STATIC_REFERENCE_HEADER))
        static_raw, static_error := json.parse(strings.trim_prefix(static_text, STATIC_REFERENCE_HEADER), .JSON, true)
        assert(static_error == nil)
        defer json.destroy_value(static_raw)
        static_ref := static_raw.(json.Object)
        testing.expect_value(fixture.t, string_field(object_field(static_ref, "person"), "name"), "葵")
        testing.expect_value(fixture.t, string_field(object_field(static_ref, "profile"), "基本情報"), "- 名前: 葵")

        reference_text := string_field(input[len(input)-2].(json.Object), "content")
        testing.expect(fixture.t, strings.has_prefix(reference_text, REFERENCE_HEADER))
        raw, ref_error := json.parse(strings.trim_prefix(reference_text, REFERENCE_HEADER), .JSON, true)
        assert(ref_error == nil)
        defer json.destroy_value(raw)
        reference := raw.(json.Object)
        stamp := string_field(reference, "now")
        iso, consumed := time.rfc3339_to_time_utc(stamp)
        testing.expect(fixture.t, consumed > 0 && abs(time.diff(iso, time.now())) < 5 * time.Second)
        testing.expect(fixture.t, string_field(reference, "time_zone") != "")
        testing.expect(fixture.t, len(array_field(object_field(reference, "continuity"), "threads")) > 0)
        memories := array_field(reference, "memories")
        found_promise := false
        for value in memories {
            memory := value.(json.Object)
            if string_field(memory, "kind") != "promise" do continue
            found_promise = string_field(memory, "status") == "active" && len(array_field(memory, "source_ids")) == 1
        }
        testing.expect(fixture.t, found_promise, "An open promise should keep its status and source ID.")

        found_quote := false
        for value in array_field(reference, "quotes") {
            quote := value.(json.Object)
            if integer_field(quote, "id") != 1 do continue
            text := string_field(quote, "content")
            if index := integer_field(quote, "input_index"); index > 0 {
                text = string_field(input[index].(json.Object), "content")
            }
            found_quote = text == "あの花火の光、ずっと忘れないよ。"
        }
        testing.expect(fixture.t, found_quote, "The quote must contain or point at the complete original.")
        prior_bytes := 0
        for value in input[1:len(input)-2] do prior_bytes += len(string_field(value.(json.Object), "content"))
        testing.expect(fixture.t, prior_bytes <= HISTORY_BYTES)
        testing.expect(fixture.t, len(input) >= 4, "Recent dialogue must survive the history budget.")
    }
    if fixture.inspect_extraction {
        testing.expect(fixture.t, on_delta == nil && len(input) == 1)
        testing.expect(fixture.t, strings.contains(instructions, "continuity_delta"))
        raw, ref_error := json.parse(string_field(input[0].(json.Object), "content"), .JSON, true)
        assert(ref_error == nil)
        defer json.destroy_value(raw)
        reference := raw.(json.Object)
        job := object_field(reference, "job")
        testing.expect_value(fixture.t, integer_field(job, "first_job_id"), i64(2))
        testing.expect_value(fixture.t, integer_field(job, "id"), i64(3))
        testing.expect_value(fixture.t, len(array_field(job, "messages")), 4)
        testing.expect(fixture.t, len(array_field(reference, "evidence")) >= 2)
    }
    if on_delta != nil {
        for i in 0..<min(len(fixture.response), fixture.stream_limit) do on_delta(fixture.response[i:i+1], data)
    }
    return strings.clone(fixture.response), ""
}

@(test)
reply_with_bounded_rag_and_hidden_state :: proc(t: ^testing.T) {
    dir, create_error := os.make_directory_temp("", "conversation-pc-session-*", context.allocator)
    assert(create_error == nil)
    defer delete(dir)
    defer os.remove_all(dir)
    path := strings.clone_to_cstring(dir)
    defer delete(path)
    defer db.conversation_close()
    assert(db.conversation_init(path))
    assert(db.conversation_import_person(TEST_PERSON), string(db.conversation_error()))
    assert(db.conversation_add_message("user", "あの花火の光、ずっと忘れないよ。") == 1)
    assert(db.conversation_add_message("assistant", "来年も夏祭りを一緒に見よう。") == 2)
    assert(db.conversation_apply_job(1, TEST_SEED), string(db.conversation_error()))
    long := strings.repeat("雑談。", 1500)
    defer delete(long)
    long_c := strings.clone_to_cstring(long)
    defer delete(long_c)
    for _ in 0..<9 {
        assert(db.conversation_add_message("user", long_c) > 0)
        assert(db.conversation_add_message("assistant", long_c) > 0)
    }
    current := strings.concatenate({
        "夏祭りで会った日を振り返りたくなったので聞きたい。", long,
        "前に一緒に出かけたときに話したことを思い出したいので、花火の約束を原文で教えて",
    })
    defer delete(current)
    current_c := strings.clone_to_cstring(current)
    defer delete(current_c)
    assert(db.conversation_add_message("user", current_c) == 21)
    lookup := query(current)
    defer delete(lookup)
    testing.expect_value(t, utf8.rune_count(lookup), 64)
    testing.expect(t, strings.has_prefix(lookup, "夏祭り") && strings.has_suffix(lookup, "花火の約束を原文で教えて"))
    term := strings.clone_to_cstring(lookup)
    defer delete(term)

    snapshot := db.conversation_context_semantic(term, "[]")
    assert(snapshot != nil, string(db.conversation_error()))
    fixture := Test_Backend{
        t = t, streamed = strings.builder_make(), inspect_prompt = true,
        stream_limit = max(int), current = current,
        response = "「来年も夏祭りを一緒に見よう。」\r\n" + STATE_MARKER + "\n" + TEST_STATE,
    }
    defer strings.builder_destroy(&fixture.streamed)
    testing.expect_value(t, reply(current, string(snapshot), fixture_request, record_delta, &fixture), "")
    testing.expect_value(t, strings.to_string(fixture.streamed), "「来年も夏祭りを一緒に見よう。」")
    testing.expect_value(t, string(db.conversation_assistant_emotion()), "嬉しい")
    assert(db.conversation_load_window(0, 80))
    testing.expect_value(t, string(db.conversation_message_text(21)), "「来年も夏祭りを一緒に見よう。」")

    assert(db.conversation_add_message("user", "ありがとう") == 23)
    fixture.inspect_prompt = false
    fixture.response = "またね。" + "\n" + STATE_MARKER + "\n" + `{"emotion":"invalid"}`
    testing.expect(t, reply("ありがとう", string(db.conversation_context_semantic("ありがとう", "[]")), fixture_request, nil, &fixture) != "")
    testing.expect_value(t, db.conversation_message_count(), 23)
    testing.expect_value(t, string(db.conversation_assistant_emotion()), "嬉しい")

    fixture.stream_limit = 0
    fixture.response = "うん。"
    fixture.attachment_text = "Thank you from an attachment"
    parts := make(json.Array, 0, 2)
    append(&parts, json_object({"type", json.String("input_text")}, {"text", json.String("ありがとう")}),
           json_object({"type", json.String("input_text")}, {"text", json.String(fixture.attachment_text)}))
    defer {
        for part in parts do delete(part.(json.Object))
        delete(parts)
    }
    testing.expect_value(t, reply("ありがとう", string(db.conversation_context_semantic("ありがとう", "[]")), fixture_request, nil, &fixture, parts), "")
    testing.expect_value(t, string(db.conversation_assistant_emotion()), "嬉しい")
    fixture.attachment_text = ""

    assert(db.conversation_add_message("user", "また今度ね") == 25)
    fixture.response = "また今度。" + "\n" + STATE_MARKER + "\nnull"
    testing.expect_value(t, reply("また今度ね", string(db.conversation_context_semantic("また今度ね", "[]")), fixture_request, nil, &fixture), "")
    testing.expect_value(t, string(db.conversation_assistant_emotion()), "")
}

@(test)
expand_short_reference_and_consolidate_pending_batch :: proc(t: ^testing.T) {
    dir, create_error := os.make_directory_temp("", "conversation-pc-extract-*", context.allocator)
    assert(create_error == nil)
    defer delete(dir)
    defer os.remove_all(dir)
    path := strings.clone_to_cstring(dir)
    defer delete(path)
    defer db.conversation_close()
    assert(db.conversation_init(path))
    assert(db.conversation_add_message("user", "夏祭りの宿を迷ってる") == 1)
    assert(db.conversation_add_message("assistant", "候補は①駅前の旅館 ②露天の宿") == 2)
    assert(db.conversation_apply_job(1, TEST_SEED), string(db.conversation_error()))
    before := query("二つ目")
    defer delete(before)
    testing.expect_value(t, before, "候補は①駅前の旅館 ②露天の宿")
    assert(db.conversation_add_message("user", "二つ目") == 3)
    after := query("二つ目")
    defer delete(after)
    testing.expect_value(t, after, before)
    assert(db.conversation_add_message("assistant", "露天の宿だね") == 4)
    assert(db.conversation_add_message("user", "夏祭りの宿は露天に決めた") == 5)
    assert(db.conversation_add_message("assistant", "露天の宿に決まりだね") == 6)

    vague := query("あの件どうなった？")
    defer delete(vague)
    testing.expect_value(t, vague, "夏祭りの宿は駅前と露天の順で候補。予算待ち。")

    fixture := Test_Backend{
        t = t, inspect_extraction = true,
        response = `{"memories":[],"continuity_delta":{"threads":[{"key":"夏祭り","status":"resolved","text":"夏祭りの宿は露天に決定。","source_ids":[2,5,6]}]},"first_job_id":999}`,
    }
    testing.expect_value(t, extract(fixture_request, &fixture), "")
    testing.expect_value(t, string(db.conversation_pending_job()), "{}")
    testing.expect(t, strings.contains(string(db.conversation_context_semantic("夏祭り", "[]")), "夏祭りの宿は露天に決定。"))
    testing.expect_value(t, extract(fixture_request, &fixture), "")
    testing.expect_value(t, fixture.calls, 1)
}

@(test)
block_sliding_retains_60_messages_and_stabilizes_cache_prefix :: proc(t: ^testing.T) {
    dir, create_error := os.make_directory_temp("", "conversation-pc-cache-*", context.allocator)
    assert(create_error == nil)
    defer delete(dir)
    defer os.remove_all(dir)
    path := strings.clone_to_cstring(dir)
    defer delete(path)
    defer db.conversation_close()
    assert(db.conversation_init(path))
    assert(db.conversation_import_person(TEST_PERSON), string(db.conversation_error()))
    assert(db.conversation_add_message("user", "山梨の図書館で青い本を読んだ") == 1)
    assert(db.conversation_add_message("assistant", "青い本、覚えておくね") == 2)
    for i in 3..=80 {
        role: cstring = "user" if i % 2 == 1 else "assistant"
        assert(db.conversation_add_message(role, "会話ターンの記録") == i64(i))
    }

    build_array :: proc(text, snapshot: string) -> json.Array {
        arena: virtual.Arena
        assert(virtual.arena_init_growing(&arena) == nil)
        defer virtual.arena_destroy(&arena)
        encoded, err := reply_input(text, snapshot, virtual.arena_allocator(&arena))
        assert(err == "")
        parsed, parse_err := json.parse(encoded, .JSON, true)
        assert(parse_err == nil)
        return parsed.(json.Array)
    }

    assert(db.conversation_add_message("user", "81番目の質問") == 81)
    arr1 := build_array("81番目の質問", string(db.conversation_context_semantic("81番目の質問", "[]")))
    defer json.destroy_value(arr1)
    // input[0] = static, input[1..60] = messages 21..80, input[61] = dynamic, input[62] = current 81
    testing.expect_value(t, len(arr1), 63)
    ref1_raw, r1_err := json.parse(strings.trim_prefix(string_field(arr1[61].(json.Object), "content"), REFERENCE_HEADER), .JSON, true)
    assert(r1_err == nil)
    defer json.destroy_value(ref1_raw)
    hist1 := array_field(ref1_raw.(json.Object), "history")
    testing.expect_value(t, len(hist1), 61)
    testing.expect_value(t, integer_field(hist1[0].(json.Object), "id"), i64(21))
    testing.expect_value(t, integer_field(hist1[60].(json.Object), "id"), i64(81))
    testing.expect_value(t, integer_field(hist1[60].(json.Object), "input_index"), i64(62))

    assert(db.conversation_add_message("assistant", "82番目の返答") == 82)
    assert(db.conversation_add_message("user", "図書館の青い本って覚えてる？") == 83)
    arr2 := build_array("図書館の青い本って覚えてる？", string(db.conversation_context_semantic("図書館の青い本って覚えてる？", "[]")))
    defer json.destroy_value(arr2)
    // Still anchored at 21 -> prefix input[0..60] must be byte-for-byte identical even with old FTS hit!
    testing.expect_value(t, len(arr2), 65)
    for i in 0..=60 {
        testing.expect_value(t, string_field(arr2[i].(json.Object), "role"), string_field(arr1[i].(json.Object), "role"))
        testing.expect_value(t, string_field(arr2[i].(json.Object), "content"), string_field(arr1[i].(json.Object), "content"))
    }
    testing.expect_value(t, string_field(arr2[61].(json.Object), "content"), "81番目の質問")
    testing.expect_value(t, string_field(arr2[62].(json.Object), "content"), "82番目の返答")
    ref2_raw, r2_err := json.parse(strings.trim_prefix(string_field(arr2[63].(json.Object), "content"), REFERENCE_HEADER), .JSON, true)
    assert(r2_err == nil)
    defer json.destroy_value(ref2_raw)
    evidence2 := array_field(ref2_raw.(json.Object), "evidence")
    testing.expect(t, len(evidence2) >= 1 && strings.contains(string_field(evidence2[0].(json.Object), "content"), "山梨の図書館"))

    // Advance past the 20-message block boundary to 101: anchor slides cleanly from 21 to 41.
    for i in 84..=100 {
        role: cstring = "user" if i % 2 == 1 else "assistant"
        assert(db.conversation_add_message(role, "続きの雑談") == i64(i))
    }
    assert(db.conversation_add_message("user", "101番目の質問") == 101)
    arr3 := build_array("101番目の質問", string(db.conversation_context_semantic("101番目の質問", "[]")))
    defer json.destroy_value(arr3)
    testing.expect_value(t, len(arr3), 63)
    ref3_raw, r3_err := json.parse(strings.trim_prefix(string_field(arr3[61].(json.Object), "content"), REFERENCE_HEADER), .JSON, true)
    assert(r3_err == nil)
    defer json.destroy_value(ref3_raw)
    hist3 := array_field(ref3_raw.(json.Object), "history")
    testing.expect_value(t, integer_field(hist3[0].(json.Object), "id"), i64(41))
    testing.expect_value(t, integer_field(hist3[60].(json.Object), "id"), i64(101))
}
