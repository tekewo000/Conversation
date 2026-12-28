package rag

import db "../../core"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
missing_assets_disable_semantics :: proc(t: ^testing.T) {
    index: Index
    testing.expect(t, !open(&index, ""))
    testing.expect(t, !sync(&index))
    testing.expect_value(t, candidates(&index, "散歩"), "")
    close(&index)
}

@(test)
native_ruri_and_incremental_recall :: proc(t: ^testing.T) {
    assets := os.get_env_alloc("CONVERSATION_RAG_TEST_ASSETS", context.allocator)
    if !testing.expect(t, assets != "", "Set CONVERSATION_RAG_TEST_ASSETS to the directory prepared by setup-pc-rag.ps1") do return
    defer delete(assets)
    index: Index
    started := time.tick_now()
    if !testing.expect(t, open(&index, assets), "Expected the pinned native model and tokenizer to open") do return
    defer close(&index)
    open_ms := time.duration_milliseconds(time.tick_since(started))

    fixtures := []struct{ text: string, ids: []i64 } {
        {"検索クエリ: 雨の日の過ごし方 😀", {1, 3481, 46843, 287, 271, 25467, 49579, 271, 255, 174, 167, 143, 2}},
        {"a  b\tc\nd\re", {1, 351, 271, 1097, 24, 418, 25, 374, 28, 347, 2}},
        {"Ａａ半角ｶﾀｶﾅ", {1, 3511, 11139, 55399, 10523, 11870, 10523, 27605, 2}},
        {" \u3000 hi \u00a0 ", {1, 271, 332, 25739, 271, 3538, 271, 2}},
        {"<s> <unk> </s>", {1, 366, 280, 341, 582, 18832, 341, 271, 441, 280, 341, 2}},
        {"𠀋 💩", {1, 255, 175, 143, 154, 271, 255, 174, 161, 184, 2}},
        {"🫠🫠 áá \x00", {1, 255, 174, 186, 175, 255, 174, 186, 175, 285, 27438, 7815, 271, 15, 2}},
        {"", {1, 2}},
    }
    ids_buffer: [TOKEN_LIMIT]i64
    for fixture in fixtures {
        size, tokenized := tokenize(&index.tokenizer, fixture.text, &ids_buffer)
        testing.expect(t, tokenized && slice.equal(ids_buffer[:size], fixture.ids), fixture.text)
    }
    long_input := strings.repeat("🫠", 800)
    defer delete(long_input)
    size, tokenized := tokenize(&index.tokenizer, long_input, &ids_buffer)
    assert(tokenized && size == TOKEN_LIMIT && ids_buffer[0] == 1 && ids_buffer[255] == 2)
    bytes := [4]i64{255, 174, 186, 175}
    for id, i in ids_buffer[1:255] {
        testing.expect_value(t, id, bytes[i%4])
    }

    query := "土砂降りのときはどうする？"
    texts := []string{
        "雨が強い日は外出を控えて家で過ごすのが好きです。",
        "卵と小麦粉でケーキを作るのが趣味です。",
        "テニスのサーブを練習しています。",
    }
    q, embedded := embed(&index.model, &index.tokenizer, "検索クエリ: 土砂降りのときはどうする？")
    assert(embedded, "Expected actual 256-dimensional native inference")
    scores: [3]f32
    expected := [3]f32{0.86499, 0.76239, 0.80858}
    for text, i in texts {
        document := strings.concatenate({"検索文書: ", text})
        defer delete(document)
        vector, embedded_document := embed(&index.model, &index.tokenizer, document)
        assert(embedded_document)
        scores[i] = dot(&q, &vector)
        testing.expect(t, math.abs(scores[i]-expected[i]) < 0.015, "Embedding must match the ONNX Runtime reference")
    }
    testing.expect(t, scores[0] > scores[1] && scores[0] > scores[2], "The paraphrase should rank first")

    dir, temp_error := os.make_directory_temp("", "conversation-pc-rag-*", context.allocator)
    assert(temp_error == nil)
    defer delete(dir)
    defer os.remove_all(dir)
    path := strings.clone_to_cstring(dir)
    defer delete(path)
    assert(db.conversation_init(path), string(db.conversation_error()))
    defer db.conversation_close()
    assert(db.conversation_add_message("user", "悪天候では出かけず家にいます。料理と運動も好きです。") == 1)
    assert(db.conversation_add_message("assistant", "普段の過ごし方ですね。") == 2)
    initial :: `{"memories":[
        {"kind":"fact","actor":"user","subject":"user","key":"rain","text":"雨が強い日は外出を控えて家で過ごすのが好きです。","scope":"real","certainty":"explicit","source_ids":[1]},
        {"kind":"fact","actor":"user","subject":"user","key":"baking","text":"卵と小麦粉でケーキを作るのが趣味です。","scope":"real","certainty":"explicit","source_ids":[1]},
        {"kind":"fact","actor":"user","subject":"user","key":"tennis","text":"テニスのサーブを練習しています。","scope":"real","certainty":"explicit","source_ids":[1]}
    ]}`
    assert(db.conversation_apply_job(1, initial), string(db.conversation_error()))
    batch: Batch
    assert(read_batch(&index, &batch))
    // Other core calls can reuse the borrowed embedding JSON before inference.
    assert(db.conversation_context("雨") != nil)
    assert(apply_batch(&index, &batch))
    assert(index.cursor == 3 && len(index.records) == 3 && batch.count == 0)
    testing.expect(t, !sync(&index))
    encoded := candidates(&index, query)
    defer delete(encoded)
    result: []i64
    assert(json.unmarshal_string(encoded, &result, .JSON) == nil)
    defer delete(result)
    testing.expect(t, len(result) != 0 && result[0] == 1)
    semantic := strings.clone_to_cstring(encoded)
    defer delete(semantic)
    found := db.conversation_context_semantic("土砂降り", semantic)
    testing.expect(t, found != nil && strings.contains(string(found), texts[0]))

    elapsed: [50]f64
    for &measurement in elapsed {
        start := time.tick_now()
        result := candidates(&index, query)
        measurement = time.duration_milliseconds(time.tick_since(start))
        assert(result == encoded)
        delete(result)
    }
    slice.sort(elapsed[:])
    fmt.printf("Ruri open %.1f ms, cosine %v, warm query p50 %.2f ms p95 %.2f ms (%d samples)\n",
               open_ms, scores, elapsed[24], elapsed[47], len(elapsed))

    assert(db.conversation_add_message("user", "雨の日でも外出するようになりました。") == 3)
    assert(db.conversation_add_message("assistant", "過ごし方が変わったんですね。") == 4)
    updated :: `{"memories":[{"kind":"fact","actor":"user","subject":"user","key":"rain","text":"雨の日でも外出します。","scope":"real","certainty":"explicit","source_ids":[3],"supersedes_id":1}]}`
    assert(db.conversation_apply_job(2, updated), string(db.conversation_error()))
    assert(sync(&index))
    _, stale := index.slots[1]
    _, current := index.slots[4]
    testing.expect(t, !stale && current && index.cursor == 4 && len(index.records) == 3)
}

@(test)
flat_scan_respects_limit_and_ties :: proc(t: ^testing.T) {
    population := make([]Vector_Record, 100000)
    defer delete(population)
    query: Vector
    query[0] = {1, 0, 0, 0}
    for &record, i in population {
        record.id = i64(len(population)-i)
        record.vector[0] = {0.7, 0, 0, 0}
    }
    population[0].vector[0] = {0.5, 0, 0, 0}
    population[1].vector[0] = {1, 0, 0, 0}
    matches: [LIMIT]Match
    times: [40]f64
    for &elapsed in times {
        started := time.tick_now()
        count := rank(population, &query, &matches)
        elapsed = time.duration_milliseconds(time.tick_since(started))
        assert(count == LIMIT)
        assert(matches[0].id == i64(len(population)-1) && matches[1].id == 1 && matches[LIMIT-1].id == LIMIT-1)
    }
    slice.sort(times[:])
    fmt.printf("Flat 256-dimensional scan of %d vectors p50 %.2f ms p95 %.2f ms (%d samples)\n",
               len(population), times[19], times[37], len(times))
}
