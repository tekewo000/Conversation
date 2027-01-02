#+build windows
package provider

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:unicode/utf8"

@(private)
SEND_LIMIT :: 16 * 1024 * 1024
@(private)
WIRE_LIMIT :: 32 * 1024 * 1024
@(private)
BAD_STREAM :: "Could not read the ChatGPT response."
@(private)
INCOMPLETE_STREAM :: "The ChatGPT response did not complete."
@(private)
LARGE_STREAM :: "The ChatGPT response was too large."
@(private)
EMPTY_STREAM :: "ChatGPT returned no text."

Delta_Proc :: #type proc(delta: string, data: rawptr)

@(private)
Stream_Mode :: enum { Detect, Json, Events }

@(private)
Response_Stream :: struct {
    mode: Stream_Mode,
    wire_size: int,
    pending_cr: bool,
    line, event, output: strings.Builder,
    hidden: map[string]bool,
    callback: Delta_Proc,
    callback_data: rawptr,
    callback_temp: mem.Allocator,
    persistent: mem.Allocator,
}

@(private)
new_response_stream :: proc(callback: Delta_Proc, data: rawptr, callback_temp, persistent: mem.Allocator) -> Response_Stream {
    return {
        line = strings.builder_make(persistent),
        event = strings.builder_make(persistent),
        output = strings.builder_make(persistent),
        hidden = make(map[string]bool, 8, persistent),
        callback = callback,
        callback_data = data,
        callback_temp = callback_temp,
        persistent = persistent,
    }
}

@(private)
emit_delta :: proc(stream: ^Response_Stream, value: string) {
    if value == "" || stream.callback == nil do return
    context.temp_allocator = stream.callback_temp
    stream.callback(value, stream.callback_data)
}

@(private)
visible_channel :: proc(object: json.Object) -> bool {
    channel := text_field(object, "channel")
    return channel == "" || channel == "final"
}

@(private)
visible_message :: proc(object: json.Object) -> bool {
    kind, role := text_field(object, "type"), text_field(object, "role")
    return (kind == "" || kind == "message") && (role == "" || role == "assistant") && visible_channel(object)
}

@(private)
complete_response :: proc(stream: ^Response_Stream, response: json.Object, allocator: mem.Allocator) -> (answer, err: string) {
    if text_field(response, "status") != "completed" do return "", INCOMPLETE_STREAM
    completed := strings.builder_make(context.temp_allocator)
    items, _ := response["output"].(json.Array)
    for entry in items {
        item := object_field(entry)
        if item == nil do return "", BAD_STREAM
        if !visible_message(item) do continue
        content, _ := item["content"].(json.Array)
        for value in content {
            part := object_field(value)
            if part == nil do return "", BAD_STREAM
            text: string
            ok := true
            switch text_field(part, "type") {
            case "output_text": text, ok = part["text"].(string)
            case "refusal": text, ok = part["refusal"].(string)
            }
            if !ok do return "", BAD_STREAM
            if strings.builder_len(completed) + len(text) > BODY_LIMIT do return "", LARGE_STREAM
            strings.write_string(&completed, text)
        }
    }
    result := strings.to_string(completed)
    text_so_far := strings.to_string(stream.output)
    if result == "" && len(items) == 0 do result = text_so_far
    if result == "" do return "", EMPTY_STREAM
    if strings.has_prefix(result, text_so_far) do emit_delta(stream, result[len(text_so_far):])
    return strings.clone(result, allocator), ""
}

@(private)
stream_event :: proc(stream: ^Response_Stream, data: string, arena: ^virtual.Arena, allocator: mem.Allocator) -> (answer, err: string) {
    if strings.trim_space(data) == "[DONE]" do return "", INCOMPLETE_STREAM
    scope := virtual.arena_temp_begin(arena)
    defer virtual.arena_temp_end(scope)
    context.temp_allocator = virtual.arena_allocator(arena)
    event, parsed := parse_object(data)
    if !parsed do return "", BAD_STREAM
    typ := text_field(event, "type")
    switch typ {
    case "response.output_item.added":
        item := object_field(event["item"])
        if item == nil do return "", BAD_STREAM
        id := text_field(item, "id")
        if id != "" && !visible_message(item) && !stream.hidden[id] {
            if len(stream.hidden) >= 4096 || len(id) > 512 do return "", LARGE_STREAM
            stream.hidden[strings.clone(id, stream.persistent)] = true
        }
    case "response.output_text.delta", "response.refusal.delta":
        if !visible_channel(event) || stream.hidden[text_field(event, "item_id")] do return "", ""
        delta, ok := event["delta"].(string)
        if !ok do return "", BAD_STREAM
        if strings.builder_len(stream.output) + len(delta) > BODY_LIMIT do return "", LARGE_STREAM
        strings.write_string(&stream.output, delta)
        emit_delta(stream, delta)
    case "response.completed":
        return complete_response(stream, object_field(event["response"]), allocator)
    case "response.failed", "error":
        response := object_field(event["response"])
        failure := object_field(event["error"] if response == nil else response["error"])
        code := text_field(failure, "code") if failure != nil else text_field(event, "code")
        if strings.has_prefix(code, "subscription_sharing_usage_") || code == "context_length_exceeded" {
            return "", safe_http_error(0, code)
        }
        return "", INCOMPLETE_STREAM
    case "response.incomplete":
        return "", INCOMPLETE_STREAM
    case "":
        return "", BAD_STREAM
    }
    return "", ""
}

@(private)
stream_line :: proc(stream: ^Response_Stream, line: string, arena: ^virtual.Arena, allocator: mem.Allocator) -> (answer, err: string) {
    if !utf8.valid_string(line) do return "", BAD_STREAM
    if line == "" {
        if strings.builder_len(stream.event) == 0 do return "", ""
        defer strings.builder_reset(&stream.event)
        return stream_event(stream, strings.to_string(stream.event), arena, allocator)
    }
    if strings.has_prefix(line, "data:") {
        value := line[5:]
        if strings.has_prefix(value, " ") do value = value[1:]
        if strings.builder_len(stream.event) + len(value) + 1 > BODY_LIMIT do return "", LARGE_STREAM
        strings.write_string(&stream.event, value)
        strings.write_byte(&stream.event, '\n')
    }
    return "", ""
}

@(private)
ingest_stream :: proc(stream: ^Response_Stream, chunk: []byte, event_arena: ^virtual.Arena, allocator: mem.Allocator) -> (answer, err: string) {
    stream.wire_size += len(chunk)
    if stream.wire_size > WIRE_LIMIT do return "", LARGE_STREAM
    rest := chunk
    if stream.mode == .Detect {
        // Hold at most three leading bytes so a split UTF-8 BOM can be removed.
        bom := "\xef\xbb\xbf"
        for len(rest) > 0 {
            octet := rest[0]
            lead := strings.to_string(stream.line)
            if (lead == "" || strings.has_prefix(bom, lead)) && len(lead) < len(bom) && octet == bom[len(lead)] {
                strings.write_byte(&stream.line, octet)
                rest = rest[1:]
                if strings.builder_len(stream.line) == len(bom) do strings.builder_reset(&stream.line)
                continue
            }
            if lead != "" do return "", BAD_STREAM
            if octet == ' ' || octet == '\n' || octet == '\r' || octet == '\t' {
                rest = rest[1:]
                continue
            }
            stream.mode = .Json if octet == '{' else .Events
            break
        }
        if stream.mode == .Detect do return "", ""
    }
    if stream.mode == .Json {
        if strings.builder_len(stream.line) + len(rest) > BODY_LIMIT do return "", LARGE_STREAM
        strings.write_bytes(&stream.line, rest)
        return "", ""
    }
    for len(rest) > 0 {
        if stream.pending_cr {
            stream.pending_cr = false
            if rest[0] == '\n' {
                rest = rest[1:]
                continue
            }
        }
        end := 0
        for end < len(rest) && rest[end] != '\r' && rest[end] != '\n' do end += 1
        if strings.builder_len(stream.line) + end > BODY_LIMIT do return "", LARGE_STREAM
        strings.write_bytes(&stream.line, rest[:end])
        if end == len(rest) do return "", ""
        stream.pending_cr = rest[end] == '\r'
        rest = rest[end+1:]
        complete, fail := stream_line(stream, strings.to_string(stream.line), event_arena, allocator)
        strings.builder_reset(&stream.line)
        if complete != "" || fail != "" do return complete, fail
    }
    return "", ""
}

@(private)
finish_stream :: proc(stream: ^Response_Stream, allocator: mem.Allocator) -> (answer, err: string) {
    if stream.mode != .Json do return "", INCOMPLETE_STREAM
    response, parsed := parse_object(strings.to_string(stream.line))
    if !parsed || text_field(response, "object") != "response" do return "", BAD_STREAM
    return complete_response(stream, response, allocator)
}

@(private)
response_body :: proc(model, instructions, input_json: string, effort := "", fast := false, cache_key := "") -> (string, string) {
    trimmed_input := strings.trim_space(input_json)
    if model == "" || len(model) > 512 || !utf8.valid_string(model) do return "", "Choose a valid ChatGPT model."
    if len(instructions) + len(trimmed_input) > SEND_LIMIT do return "", "ChatGPT input is too large."
    if !utf8.valid_string(instructions) || !valid_json_array(trimmed_input) {
        return "", "ChatGPT input must be a JSON array."
    }
    // Preserve the caller's input array exactly, including numeric and attachment values.
    model_json, model_err := json.marshal(model, allocator=context.temp_allocator)
    instructions_json, instructions_err := json.marshal(instructions, allocator=context.temp_allocator)
    if model_err != nil || instructions_err != nil do return "", "Could not encode the ChatGPT request."
    reasoning: string
    if effort != "" {
        if !catalog_text_valid(effort, 128) do return "", "Choose a valid ChatGPT reasoning effort."
        effort_json, effort_err := json.marshal(effort, allocator=context.temp_allocator)
        if effort_err != nil do return "", "Could not encode the ChatGPT request."
        reasoning = fmt.tprintf(",\"reasoning\":%s\"effort\":%s}", "{", string(effort_json))
    }
    cache_field: string
    if cache_key != "" {
        if !catalog_text_valid(cache_key, 64) do return "", "Choose a valid ChatGPT prompt cache key."
        cache_json, cache_err := json.marshal(cache_key, allocator=context.temp_allocator)
        if cache_err != nil do return "", "Could not encode the ChatGPT request."
        cache_field = fmt.tprintf(",\"prompt_cache_key\":%s", string(cache_json))
    }
    tier := "priority" if fast else "default"
    body := fmt.tprintf("%s\"model\":%s,\"instructions\":%s,\"input\":%s,\"stream\":true,\"store\":false,\"service_tier\":\"%s\"%s%s}",
                         "{", string(model_json), string(instructions_json), trimmed_input, tier, reasoning, cache_field)
    if len(body) > SEND_LIMIT do return "", "ChatGPT input is too large."
    return body, ""
}

// on_delta runs on the calling thread. Each delta is borrowed for that call.
// On success the caller owns the answer. Failures return a static error string.
request :: proc(directory, model, instructions, input_json: string, on_delta: Delta_Proc, data: rawptr, effort := "", fast := false, cache_key := "") -> (answer, error_message: string) {
    caller_allocator := context.allocator
    caller_temp := context.temp_allocator
    arena, event_arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil do return "", BAD_STREAM
    defer virtual.arena_destroy(&arena)
    if virtual.arena_init_growing(&event_arena) != nil do return "", BAD_STREAM
    defer virtual.arena_destroy(&event_arena)
    context.temp_allocator = virtual.arena_allocator(&arena)
    body, body_err := response_body(model, instructions, input_json, effort, fast, cache_key)
    if body_err != "" do return "", body_err
    token, access_err := access_token(directory)
    if access_err != "" do return "", access_err

    headers := fmt.tprintf("Accept: text/event-stream\r\nContent-Type: application/json\r\nAuthorization: Bearer %s\r\n", token)
    http, opened := open_http(API_HOST, "/v1/responses", "POST", headers, transmute([]byte)body)
    if !opened do return "", NETWORK_ERROR
    defer close_http(http)
    if http.status != 200 {
        failure, read := read_body(http, 65536)
        code := error_code(failure) if read else ""
        if http.status == 401 || code == "invalid_grant" do invalidate_access(directory, token)
        return "", safe_http_error(http.status, code)
    }

    stream := new_response_stream(on_delta, data, caller_temp, context.temp_allocator)
    buffer: [8192]byte
    for {
        count, read := read_http(http, buffer[:], streaming=true)
        if !read do return "", NETWORK_ERROR
        if count == 0 do return finish_stream(&stream, caller_allocator)
        result, stream_err := ingest_stream(&stream, buffer[:count], &event_arena, caller_allocator)
        if result != "" || stream_err != "" do return result, stream_err
    }
}
