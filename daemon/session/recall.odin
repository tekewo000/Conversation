package session

import db "../../core"
import "core:encoding/json"
import "core:mem/virtual"
import "core:strings"
import "core:unicode/utf8"

// Only vague references need a preliminary lexical context. Both lexical and
// semantic retrieval should use the same expanded query.
query :: proc(input: string) -> string {
    text := strings.trim_space(input)
    if followup(text) {
        arena: virtual.Arena
        if virtual.arena_init_growing(&arena) == nil {
            defer virtual.arena_destroy(&arena)
            snapshot := db.conversation_context_semantic("", "[]")
            if snapshot != nil {
                root, parsed := json.parse(string(snapshot), .JSON, true, virtual.arena_allocator(&arena))
                if parsed == nil do return bounded_lookup(recall_topic(text, root.(json.Object)))
            }
        }
    }
    return bounded_lookup(text)
}

bounded_lookup :: proc(text: string) -> string {
    // Keep the opening subject and the final question or correction of a long input.
    count, head := 0, 0
    for _, offset in text {
        if count == 23 do head = offset
        if count == 64 {
            tail := len(text)
            for _ in 0..<40 {
                _, size := utf8.decode_last_rune(text[:tail])
                tail -= size
            }
            return strings.concatenate({text[:head], " ", text[tail:]})
        }
        count += 1
    }
    return strings.clone(text)
}

followup :: proc(input: string) -> bool {
    if len(input) == 0 || len(input) > 128 do return false
    text := strings.trim_right(input, "。？！?!. 　")
    if ordinal(text) do return true
    switch text {
    case "what happened", "any update", "continue", "the other one", "do you remember", "where were we":
        return true
    }
    for prefix in ([3]string{"この前言ってた", "さっき言ってた", "前に言ってた"}) {
        text = strings.trim_space(strings.trim_prefix(text, prefix))
    }
    for prefix in ([15]string{
        "前回の続き", "この前の続き", "この間の話", "この前の話", "前回の話",
        "こないだの件", "この前の件", "前の件", "前の話", "さっきの話",
        "あの件", "その件", "あれ", "それ", "続き",
    }) {
        if !strings.has_prefix(text, prefix) do continue
        text = strings.trim_left(strings.trim_prefix(text, prefix), "、, 　")
        for suffix in ([3]string{"って", "は", "の"}) {
            if strings.has_prefix(text, suffix) {
                text = strings.trim_left(strings.trim_prefix(text, suffix), "、, 　")
                break
            }
        }
        return text == "" || followup_question(text)
    }
    return followup_question(text)
}

followup_question :: proc(text: string) -> bool {
    switch text {
    case "どうなった", "どうした", "どうする", "覚えてる", "覚えている", "何だった",
         "どこまでいった", "どこまで行った", "どこまで話した", "教えて", "話そう", "聞かせて", "しよう":
        return true
    }
    return false
}

ordinal :: proc(input: string) -> bool {
    if len(input) > 128 do return false
    text := input
    for prefix in ([7]string{"うん", "じゃあ", "やっぱり", "それなら", "なら", "では", "、"}) {
        text = strings.trim_space(strings.trim_prefix(text, prefix))
    }
    for prefix in ([9]string{"最初の", "最後の", "前者", "後者", "そっち", "あっち", "first one", "second one", "last one"}) {
        if strings.has_prefix(text, prefix) do return true
    }
    first, size := utf8.decode_rune(text)
    if first >= '①' && first <= '⑩' do return true
    if strings.contains_rune("一二三四五六七八九123456789１２３４５６７８９", first) {
        return strings.has_prefix(text[size:], "つ目") || strings.has_prefix(text[size:], "番")
    }
    return false
}

recall_topic :: proc(text: string, snapshot: json.Object) -> string {
    turns := array_field(snapshot, "messages")
    last := len(turns)
    for i := last - 1; i >= 0; i -= 1 {
        row := turns[i].(json.Object)
        if string_field(row, "annotation") != "" do continue
        if string_field(row, "role") == "user" && strings.trim_space(string_field(row, "content")) == text do last = i
        break
    }
    if ordinal(text) && last > 0 {
        frame := working_frame(turns, last)
        if frame.choices >= 0 do return string_field(turns[frame.choices].(json.Object), "content")
    }

    recent_ids: [2]i64
    recent_topic := ""
    count := 0
    for i := last - 1; i >= 0 && count < len(recent_ids); i -= 1 {
        row := turns[i].(json.Object)
        if string_field(row, "annotation") != "" do continue
        if count > 0 && integer_field(row, "id") + 12 < recent_ids[0] do break
        recent_ids[count] = integer_field(row, "id")
        count += 1
        if recent_topic == "" && string_field(row, "role") == "user" {
            content := strings.trim_space(string_field(row, "content"))
            if !followup(content) do recent_topic = content
        }
    }
    unfinished, matched := "", ""
    unfinished_count, matched_count := 0, 0
    for entry in array_field(object_field(snapshot, "continuity"), "threads") {
        thread := entry.(json.Object)
        status := string_field(thread, "status")
        topic := strings.trim_space(string_field(thread, "text"))
        if (status != "active" && status != "paused") || topic == "" do continue
        unfinished = topic
        unfinished_count += 1
        for source in array_field(thread, "source_ids") {
            id := source.(json.Integer)
            if id > 0 && (id == recent_ids[0] || id == recent_ids[1]) {
                matched = topic
                matched_count += 1
                break
            }
        }
    }
    if matched_count == 1 do return matched
    if unfinished_count == 1 do return unfinished
    if unfinished_count == 0 && recent_topic != "" do return recent_topic
    return text
}

Working_Frame :: struct {
    choices, correction, speaker, question: int,
}

working_frame :: proc(turns: json.Array, current: int) -> Working_Frame {
    frame := Working_Frame{-1, -1, -1, -1}
    latest := integer_field(turns[min(current, len(turns)-1)].(json.Object), "id")
    for i := current - 1; i >= 0; i -= 1 {
        row := turns[i].(json.Object)
        if integer_field(row, "id") + 12 < latest do break
        if string_field(row, "annotation") != "" do continue
        content := string_field(row, "content")
        if frame.choices < 0 && choices(content) do frame.choices = i
        if string_field(row, "role") != "user" do continue
        if frame.correction < 0 && any_contains(content, {"訂正", "じゃなく", "ではなく", "取り消", "やっぱり", "変更", "に決め", "にするよ", "にしよう", "正しくは", "間違い", "間違え", "correction"}) {
            frame.correction = i
        }
        if frame.speaker < 0 && (strings.has_prefix(content, "（") || strings.has_prefix(content, "(")) {
            frame.speaker = i
        }
        if frame.question < 0 && any_contains(content, {"?", "？"}) do frame.question = i
    }
    return frame
}

choices :: proc(text: string) -> bool {
    if ordinal(text) && !any_contains(text, {"②", "2.", "２．"}) do return false
    return any_contains(text, {"候補", "選択肢", "どちら", "どっち", "①", "②", "③", "1.", "１．", "1、", "choice", "option"})
}

any_contains :: proc(text: string, terms: []string) -> bool {
    for term in terms {
        if strings.contains(text, term) do return true
    }
    return false
}
