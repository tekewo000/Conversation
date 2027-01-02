package main

import "core:fmt"
import "core:os"
import "core:strings"
import win "core:sys/windows"
import "core:testing"
import "core:time"

@(test)
agy_prompt_sends_exact_model_and_streams_only_reply :: proc(t: ^testing.T) {
    link := Agy_Link{
        buffer=make([dynamic]byte, 0, 2048, context.temp_allocator),
        deadline=time.tick_add(time.tick_now(), time.Second),
        session_id="chat",
    }
    defer agy_close(&link)
    requests: win.HANDLE
    assert(bool(win.CreatePipe(&requests, &link.input, nil, AGY_PIPE_SIZE)))
    defer win.CloseHandle(requests)
    replies := `{"jsonrpc":"2.0","id":1,"result":{}}` + "\n" +
        `{"jsonrpc":"2.0","id":"ask","method":"session/request_permission","params":{}}` + "\n" +
        `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"elsewhere","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"other"}}}}` + "\n" +
        `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"private"}}}}` + "\n" +
        `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"こんにちは"}}}}` + "\n" +
        `{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"chat","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"！"}}}}` + "\n" +
        `{"jsonrpc":"2.0","id":2,"result":{"stopReason":"end_turn"}}` + "\n"
    append(&link.buffer, ..transmute([]byte)replies)
    streamed := strings.builder_make()
    defer strings.builder_destroy(&streamed)
    capture :: proc(text: string, data: rawptr) { _, _ = strings.write_string(cast(^strings.Builder)data, text) }
    answer, err := agy_prompt(&link, "gemini-helium-low", "応答して", capture, &streamed)
    defer delete(answer)
    testing.expect(t, err == "" && answer == "こんにちは！")
    testing.expect(t, strings.to_string(streamed) == answer)
    request_bytes: [4096]byte
    size: u32
    assert(bool(win.ReadFile(requests, &request_bytes[0], len(request_bytes), &size, nil)))
    request_text := string(request_bytes[:size])
    testing.expect(t, strings.contains(request_text, "session/set_model") && strings.contains(request_text, "gemini-helium-low"))
    testing.expect(t, strings.contains(request_text, "session/prompt") && strings.contains(request_text, "応答して"))
    testing.expect(t, strings.contains(request_text, "cancelled"))
}

@(test)
agy_session_record_is_bound_to_the_committed_turn :: proc(t: ^testing.T) {
    dir, create_error := os.make_directory_temp("", "conversation-agy-record-*", context.temp_allocator)
    assert(create_error == nil)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s/session.dpapi", dir)
    record := string(`{"id":"native-1","model":"agy:gemini-helium-low","through":10}`)
    assert(write_atomic(path, transmute([]byte)record, secret=true))
    testing.expect(t, agy_saved_session(path, "agy:gemini-helium-low", 10, false) == "native-1")
    testing.expect(t, agy_saved_session(path, "agy:gemini-helium-low", 11, false) == "")
    testing.expect(t, agy_saved_session(path, "agy:gemini-helium-low", 10, true) == "")
    testing.expect(t, agy_saved_session(path, "agy:gemini-helium-high", 10, false) == "")
}

// Set only when checking the installed Antigravity CLI. No model prompt is sent.
@(test)
agy_installed_catalog_and_exact_model :: proc(t: ^testing.T) {
    if os.get_env("CONVERSATION_TEST_AGY", context.temp_allocator) != "1" do return
    dir, create_error := os.make_directory_temp("", "conversation-agy-live-*", context.temp_allocator)
    assert(create_error == nil)
    defer os.remove_all(dir)
    models, err := agy_read_catalog(dir, context.allocator)
    defer for model in models { delete(model.id); delete(model.label) }
    defer delete(models)
    if !testing.expect(t, err == "" && len(models) > 0, err) do return
    link: Agy_Link
    defer agy_close(&link)
    assert(agy_open(&link, agy_executable(), agy_workspace(dir)))
    if !testing.expect(t, agy_initialize(&link) == "") do return
    _, session_error := agy_session(&link, agy_workspace(dir), "")
    if !testing.expect(t, session_error == "") do return
    id := strings.trim_prefix(models[0].id, AGY_PREFIX)
    _, model_error := agy_rpc(&link, "session/set_model", struct {sessionId, modelId: string}{link.session_id, id})
    testing.expect(t, model_error == "", model_error)
}
