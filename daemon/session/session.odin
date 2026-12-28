package session

import db "../../core"
import "core:encoding/json"
import "core:mem/virtual"
import "core:strings"
import "core:unicode/utf8"

Emit :: #type proc(delta: string, data: rawptr)
Backend :: #type proc(instructions, input_json: string, on_delta: Emit, data: rawptr) -> (answer, error_message: string)

STATE_MARKER :: "<assistant_state>"
RESPONSE_LIMIT :: db.MAX_MESSAGE_BYTES + db.ASSISTANT_STATE_MAX_BYTES + len(STATE_MARKER) + 16

// The caller must serialize access to the Odin core and save the user message
// before calling reply. The backend owns the transport, including cancellation.
reply :: proc(text, snapshot: string, backend: Backend, emit: Emit, data: rawptr, attachments: json.Array = nil) -> (err: string) {
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil do return "Could not allocate the reply context."
    defer virtual.arena_destroy(&arena)
    input, input_error := reply_input(text, snapshot, virtual.arena_allocator(&arena), attachments)
    if input_error != "" do return input_error

    stream := Reply_Stream{body = strings.builder_make(), emit = emit, data = data}
    defer strings.builder_destroy(&stream.body)
    // Backend and Emit share one callback pointer. Route them separately so
    // transport state and the provisional output are both available.
    answer, backend_error := backend_call(backend, REPLY_INSTRUCTIONS, input, &stream, data)
    defer if len(answer) > 0 do delete(answer)
    if backend_error != "" do return backend_error
    if stream.overflow || len(answer) > RESPONSE_LIMIT do return "The reply exceeded the size limit."

    visible := reply_body(answer)
    if !db.valid_text(visible) do return "The reply was empty or invalid."
    if !strings.has_prefix(visible, strings.to_string(stream.body)[:stream.emitted]) {
        return "The final reply did not match the streamed text."
    }
    body, body_error := strings.clone_to_cstring(visible)
    if body_error != nil do return "Could not allocate the reply."
    defer delete(body)
    marker := strings.index(answer, STATE_MARKER)
    id: i64
    if marker < 0 {
        id = db.conversation_add_message("assistant", body)
    } else {
        state := unfence_json(answer[marker+len(STATE_MARKER):])
        if strings.contains_rune(state, 0) do return "The reply's assistant state was invalid."
        payload, payload_error := strings.clone_to_cstring(state)
        if payload_error != nil do return "Could not allocate the assistant state."
        defer delete(payload)
        id = db.conversation_add_reply(body, payload)
    }
    if id <= 0 do return string(db.conversation_error())
    if emit != nil && stream.emitted < len(visible) do emit(visible[stream.emitted:], data)
    return ""
}

// Backend is synchronous and both the caller and core are serialized within
// each active reply thread. A transport passes its own data to the callback.
@(thread_local)
active_stream: ^Reply_Stream

backend_call :: proc(backend: Backend, instructions, input: string, stream: ^Reply_Stream, data: rawptr) -> (string, string) {
    if backend == nil do return "", "No reply backend is available."
    previous := active_stream
    active_stream = stream
    defer active_stream = previous
    return backend(instructions, input, stream_delta, data)
}

Reply_Stream :: struct {
    body: strings.Builder,
    emit: Emit,
    data: rawptr,
    emitted, received: int,
    hidden, overflow: bool,
}

stream_delta :: proc(delta: string, _: rawptr) {
    stream := active_stream
    if stream == nil || stream.overflow do return
    if len(delta) > RESPONSE_LIMIT - stream.received {
        stream.overflow = true
        return
    }
    stream.received += len(delta)
    if stream.hidden || delta == "" do return
    written, write_error := strings.write_string(&stream.body, delta)
    if write_error != nil || written != len(delta) {
        stream.overflow = true
        return
    }

    // Scan only newly received bytes and the withheld suffix. The newline
    // introducing a split state marker also stays behind the streaming cursor.
    accumulated := strings.to_string(stream.body)
    pending := accumulated[stream.emitted:]
    end := len(pending)
    if marker := strings.index(pending, STATE_MARKER); marker >= 0 {
        end = len(without_separator(pending[:marker]))
        stream.hidden = true
    } else {
        marker := STATE_MARKER
        for size := min(len(STATE_MARKER)-1, end); size > 0; size -= 1 {
            if strings.has_suffix(pending, marker[:size]) {
                end -= size
                break
            }
        }
        end = len(without_separator(pending[:end]))
        // A backend may divide a UTF-8 sequence across successive chunks.
        if end > 0 {
            point, width := utf8.decode_last_rune(pending[:end])
            if point == utf8.RUNE_ERROR && width == 1 {
                for end > 0 && pending[end-1] >= 0x80 {
                    end -= 1
                    if pending[end] >= 0xc0 do break
                }
            }
        }
    }
    if end > 0 && stream.emit != nil do stream.emit(pending[:end], stream.data)
    stream.emitted += end
}

reply_body :: proc(answer: string) -> string {
    marker := strings.index(answer, STATE_MARKER)
    if marker < 0 do return answer
    return without_separator(answer[:marker])
}

without_separator :: proc(text: string) -> string {
    return strings.trim_suffix(strings.trim_suffix(text, "\n"), "\r")
}

unfence_json :: proc(input: string) -> string {
    text := strings.trim_space(input)
    if !strings.has_suffix(text, "```") do return text
    for fence in ([3]string{"```json\r\n", "```json\n", "```\n"}) {
        if strings.has_prefix(text, fence) do return strings.trim_space(text[len(fence):len(text)-3])
    }
    return text
}
