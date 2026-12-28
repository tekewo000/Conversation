package transport

import db "../../core"
import "core:encoding/json"

Message :: struct {
    id: i64,
    role, content, annotation: string,
}

history_json :: proc(after: i32) -> string {
    count := db.conversation_message_count()
    after := max(0, count-80) if after == -1 else after
    if after < 0 || after > count do return ""
    n := min(count-after, 80)
    if !db.conversation_load_window(after, n) do return ""
    rows := make([]Message, n, context.temp_allocator)
    for &row, i in rows {
        index := after+i32(i)
        row = {db.conversation_message_id(index), string(db.conversation_message_role(index)),
               string(db.conversation_message_text(index)), string(db.conversation_message_annotation(index))}
    }
    pending := db.scalar("SELECT EXISTS(SELECT 1 FROM jobs WHERE processed=0)")
    if pending < 0 do return ""
    mood := db.conversation_assistant_emotion()
    data, err := json.marshal(struct {
        messages: []Message,
        through, total: i32,
        pending: bool,
        assistant_emotion: string,
    }{rows, after+n, count, pending!=0, string(mood)}, allocator=context.temp_allocator)
    return string(data) if err == nil else ""
}
