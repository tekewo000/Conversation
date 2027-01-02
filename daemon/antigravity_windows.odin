package main

import db "../core"
import "provider"
import "session"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:time"

AGY_PREFIX :: "agy:"
AGY_PIPE_SIZE :: 512 * 1024
AGY_SETUP_TIMEOUT :: 9 * time.Second
AGY_REPLY_TIMEOUT :: 75 * time.Second
AGY_PROTOCOL_ERROR :: "Antigravity と通信できませんでした。PC の agy を確認してください。"
AGY_LOGIN_ERROR :: "PC のターミナルで agy acp --login を実行してください。"
AGY_CATALOG_ERROR :: "Antigravity のモデル一覧を取得できません。PC で agy を確認して再読み込みしてください。"
AGY_UNAVAILABLE :: "PC に Antigravity CLI（agy）をインストールしてください。"
AGY_QUOTA_ERROR :: "Antigravity の利用枠に達しました。利用枠が回復してから再試行してください。"
AGY_ATTACHMENT_ERROR :: "Antigravity の返信はテキスト専用です。添付を外すか、会話用モデルを ChatGPT に変えてください。"

AGY_AGENT :: "---\nname: conversation-reply\ndescription: Reply to a user's messages in the Conversation chat client.\ntools: []\n---\nReply directly to the user in their language. Keep the conversation in text and do not use tools.\n"

Agy_Link :: struct {
    process, input, output: win.HANDLE,
    buffer: [dynamic]byte,
    received, request_id: int,
    deadline: time.Tick,
    session_id: string,
    resume: bool,
}

Agy_Saved_Session :: struct {
    id, model: string,
    through: i32,
}

agy_spawn_gate: sync.Mutex

agy_executable :: proc() -> string {
    local := os.get_env("LOCALAPPDATA", context.temp_allocator)
    if local != "" {
        installed := fmt.tprintf("%s/agy/bin/agy.exe", local)
        if safe_file(installed) do return installed
    }
    path := os.get_env("PATH", context.temp_allocator)
    for entry in strings.split(path, ";", context.temp_allocator) {
        directory := strings.trim(entry, "\"")
        if !filepath.is_abs(directory) do continue
        executable := fmt.tprintf("%s/agy.exe", directory)
        if safe_file(executable) do return executable
    }
    return ""
}

agy_workspace :: proc(root: string) -> string {
    sync.mutex_lock(&agy_spawn_gate)
    defer sync.mutex_unlock(&agy_spawn_gate)
    workspace, absolute_error := filepath.abs(fmt.tprintf("%s/antigravity", root), context.temp_allocator)
    if absolute_error != nil || !safe_directory(workspace) do return ""
    agents := fmt.tprintf("%s/.agents", workspace)
    definitions := fmt.tprintf("%s/agents", agents)
    if !safe_directory(agents) || !safe_directory(definitions) do return ""
    path := fmt.tprintf("%s/conversation-reply.md", definitions)
    if os.exists(path) {
        if !safe_file(path) do return ""
        file, open_error := os.open(path)
        if open_error != nil do return ""
        defer os.close(file)
        size, size_error := os.file_size(file)
        if size_error == nil && size == len(AGY_AGENT) {
            saved, read_error := os.read_entire_file(file, context.temp_allocator)
            if read_error == nil && string(saved) == AGY_AGENT do return workspace
        }
        // A modified definition must not inherit the tool permissions of a different agent.
        return ""
    }
    if !write_atomic(path, transmute([]byte)string(AGY_AGENT)) do return ""
    return workspace
}

agy_open :: proc(link: ^Agy_Link, executable, cwd: string) -> bool {
    sync.mutex_lock(&agy_spawn_gate)
    defer sync.mutex_unlock(&agy_spawn_gate)
    inheritable := win.SECURITY_ATTRIBUTES{nLength=size_of(win.SECURITY_ATTRIBUTES), bInheritHandle=true}
    child_in, child_out: win.HANDLE
    defer if child_in != nil do win.CloseHandle(child_in)
    defer if child_out != nil do win.CloseHandle(child_out)
    if !win.CreatePipe(&child_in, &link.input, &inheritable, AGY_PIPE_SIZE) ||
       !win.CreatePipe(&link.output, &child_out, &inheritable, 0) ||
       !win.SetHandleInformation(link.input, win.HANDLE_FLAG_INHERIT, 0) ||
       !win.SetHandleInformation(link.output, win.HANDLE_FLAG_INHERIT, 0) {
        return false
    }
    stderr := win.CreateFileW(win.L("NUL"), win.GENERIC_WRITE, win.FILE_SHARE_READ|win.FILE_SHARE_WRITE,
        &inheritable, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
    if stderr == win.INVALID_HANDLE_VALUE do return false
    defer win.CloseHandle(stderr)
    startup := win.STARTUPINFOW{cb=size_of(win.STARTUPINFOW), dwFlags=win.STARTF_USESTDHANDLES,
        hStdInput=child_in, hStdOutput=child_out, hStdError=stderr}
    child: win.PROCESS_INFORMATION
    command := win.utf8_to_wstring(fmt.tprintf("\"%s\" acp --agent conversation-reply --include-default-customizations=false --sandbox", executable))
    if !win.CreateProcessW(win.utf8_to_wstring(executable), command, nil, nil, true, win.CREATE_NO_WINDOW,
            nil, win.utf8_to_wstring(cwd), &startup, &child) {
        return false
    }
    win.CloseHandle(child.hThread)
    link.process = child.hProcess
    link.buffer = make([dynamic]byte, 0, 8192, context.temp_allocator)
    link.deadline = time.tick_add(time.tick_now(), AGY_SETUP_TIMEOUT)
    return true
}

agy_close :: proc(link: ^Agy_Link) {
    if link.input != nil do win.CloseHandle(link.input)
    if link.process != nil {
        if win.WaitForSingleObject(link.process, 200) == win.WAIT_TIMEOUT {
            _ = win.TerminateProcess(link.process, 1)
            _ = win.WaitForSingleObject(link.process, 1000)
        }
        win.CloseHandle(link.process)
    }
    if link.output != nil do win.CloseHandle(link.output)
    link^ = {}
}

agy_write :: proc(link: ^Agy_Link, payload: $T) -> bool {
    encoded, err := json.marshal(payload, allocator=context.temp_allocator)
    if err != nil || len(encoded) >= AGY_PIPE_SIZE do return false
    line := make([]byte, len(encoded)+1, context.temp_allocator)
    copy(line, encoded)
    line[len(encoded)] = '\n'
    written: u32
    return bool(win.WriteFile(link.input, raw_data(line), u32(len(line)), &written, nil)) && int(written) == len(line)
}

agy_read :: proc(link: ^Agy_Link) -> (json.Object, string) {
    chunk: [8192]byte
    for time.tick_diff(time.tick_now(), link.deadline) > 0 {
        if end := strings.index_byte(string(link.buffer[:]), '\n'); end >= 0 {
            line := strings.clone(string(link.buffer[:end]), context.temp_allocator)
            parser := json.make_parser(line, .JSON, parse_integers=true, allocator=context.temp_allocator)
            value, err := json.parse_value(&parser)
            remaining := len(link.buffer)-end-1
            copy(link.buffer[:remaining], link.buffer[end+1:])
            resize(&link.buffer, remaining)
            object, valid := value.(json.Object)
            if err != nil || parser.curr_token.kind != .EOF || !valid do return nil, AGY_PROTOCOL_ERROR
            return object, ""
        }
        available, read: u32
        if !win.PeekNamedPipe(link.output, nil, 0, nil, &available, nil) do return nil, AGY_PROTOCOL_ERROR
        if available == 0 {
            time.sleep(15*time.Millisecond)
            continue
        }
        if !win.ReadFile(link.output, &chunk[0], min(available, u32(len(chunk))), &read, nil) || read == 0 {
            return nil, AGY_PROTOCOL_ERROR
        }
        link.received += int(read)
        if link.received > 4*1024*1024 || len(link.buffer)+int(read) > AGY_PIPE_SIZE do return nil, AGY_PROTOCOL_ERROR
        append(&link.buffer, ..chunk[:read])
    }
    return nil, "Antigravity の応答がタイムアウトしました。"
}

agy_string :: proc(object: json.Object, field: string) -> string {
    value, _ := object[field].(json.String)
    return string(value)
}

agy_error :: proc(error: json.Object) -> string {
    code, _ := error["code"].(json.Integer)
    message := strings.to_lower(agy_string(error, "message"), context.temp_allocator)
    if code == -32000 && (strings.contains(message, "auth") || strings.contains(message, "login")) ||
       strings.contains(message, "authentication required") {
        return AGY_LOGIN_ERROR
    }
    if code == 429 || strings.contains(message, "quota") || strings.contains(message, "resource_exhausted") {
        return AGY_QUOTA_ERROR
    }
    return AGY_PROTOCOL_ERROR
}

agy_rpc :: proc(link: ^Agy_Link, method: string, params: $T, answer: ^strings.Builder = nil,
                delta: session.Emit = nil, data: rawptr = nil) -> (json.Object, string) {
    link.request_id += 1
    id := link.request_id
    if !agy_write(link, struct {jsonrpc: string, id: int, method: string, params: T}{"2.0", id, method, params}) {
        return nil, AGY_PROTOCOL_ERROR
    }
    for {
        message, err := agy_read(link)
        if err != "" do return nil, err
        incoming := agy_string(message, "method")
        if request, has_id := message["id"]; has_id && incoming != "" {
            // Text chat does not offer host tools or automatic tool approvals.
            if incoming == "session/request_permission" {
                if !agy_write(link, struct {jsonrpc: string, id: json.Value, result: struct {outcome: struct {outcome: string}}}{
                    "2.0", request, {{"cancelled"}},
                }) {
                    return nil, AGY_PROTOCOL_ERROR
                }
            } else if !agy_write(link, struct {jsonrpc: string, id: json.Value, error: struct {code: int, message: string}}{
                "2.0", request, {-32601, "Method not supported"},
            }) {
                return nil, AGY_PROTOCOL_ERROR
            }
            continue
        }
        if response_id, _ := message["id"].(json.Integer); response_id == json.Integer(id) {
            if failure, valid := message["error"].(json.Object); valid do return nil, agy_error(failure)
            result, valid := message["result"].(json.Object)
            return result, "" if valid else AGY_PROTOCOL_ERROR
        }
        if incoming != "session/update" || answer == nil do continue
        params, _ := message["params"].(json.Object)
        if agy_string(params, "sessionId") != link.session_id do continue
        update, _ := params["update"].(json.Object)
        if agy_string(update, "sessionUpdate") != "agent_message_chunk" do continue
        content, _ := update["content"].(json.Object)
        if agy_string(content, "type") != "text" do continue
        text := agy_string(content, "text")
        if text == "" do continue
        if len(text) > db.MAX_MESSAGE_BYTES - len(strings.to_string(answer^)) {
            return nil, "Antigravity の返信が長すぎます。"
        }
        n, write_error := strings.write_string(answer, text)
        if write_error != nil || n != len(text) do return nil, AGY_PROTOCOL_ERROR
        if delta != nil do delta(text, data)
    }
}

agy_initialize :: proc(link: ^Agy_Link) -> string {
    result, err := agy_rpc(link, "initialize", struct {protocolVersion: int, clientCapabilities: struct{}}{1, {}})
    if err != "" do return err
    version, _ := result["protocolVersion"].(json.Integer)
    if version != 1 do return AGY_PROTOCOL_ERROR
    agent, _ := result["agentCapabilities"].(json.Object)
    sessions, _ := agent["sessionCapabilities"].(json.Object)
    _, link.resume = sessions["resume"]
    return ""
}

agy_session :: proc(link: ^Agy_Link, cwd, previous: string) -> (json.Object, string) {
    Params :: struct {cwd: string, mcpServers: [0]string, sessionId: string `json:",omitempty"` }
    if previous != "" && link.resume {
        result, err := agy_rpc(link, "session/resume", Params{cwd=cwd, sessionId=previous})
        if err == "" {
            link.session_id = previous
            return result, ""
        }
        if err != AGY_PROTOCOL_ERROR do return nil, err
    }
    result, err := agy_rpc(link, "session/new", Params{cwd=cwd})
    if err != "" do return nil, err
    link.session_id = agy_string(result, "sessionId")
    if !preference_valid(link.session_id, 128, false) do return nil, AGY_PROTOCOL_ERROR
    return result, ""
}

agy_read_catalog :: proc(root: string, allocator: mem.Allocator) -> ([]provider.Model, string) {
    executable := agy_executable()
    if executable == "" do return nil, AGY_UNAVAILABLE
    cwd := agy_workspace(root)
    link: Agy_Link
    defer agy_close(&link)
    if cwd == "" || !agy_open(&link, executable, cwd) do return nil, AGY_CATALOG_ERROR
    if err := agy_initialize(&link); err != "" do return nil, err
    result, err := agy_session(&link, cwd, "")
    if err != "" do return nil, err
    models, _ := result["models"].(json.Object)
    options, _ := models["availableModels"].(json.Array)
    catalog := make([dynamic]provider.Model, 0, min(len(options), 128), allocator)
    for option in options {
        model, _ := option.(json.Object)
        id, name := agy_string(model, "modelId"), agy_string(model, "name")
        if !preference_valid(id, 128, false) || !preference_valid(name, 192, false) do continue
        full_id := fmt.tprintf("%s%s", AGY_PREFIX, id)
        duplicate := false
        for existing in catalog do duplicate ||= existing.id == full_id
        if duplicate do continue
        append(&catalog, {id=strings.clone(full_id, allocator), label=fmt.aprintf("Antigravity · %s", name, allocator=allocator)})
        if len(catalog) == 128 do break
    }
    if len(catalog) == 0 {
        delete(catalog)
        return nil, AGY_CATALOG_ERROR
    }
    return catalog[:], ""
}

agy_prompt :: proc(link: ^Agy_Link, model, text: string, emit: session.Emit, data: rawptr) -> (string, string) {
    Model_Params :: struct {sessionId, modelId: string}
    if _, err := agy_rpc(link, "session/set_model", Model_Params{link.session_id, model}); err != "" do return "", err
    link.deadline = time.tick_add(time.tick_now(), AGY_REPLY_TIMEOUT)
    buffer := strings.builder_make()
    defer strings.builder_destroy(&buffer)
    Content :: struct {type, text: string}
    Prompt_Params :: struct {sessionId: string, prompt: [1]Content}
    result, err := agy_rpc(link, "session/prompt", Prompt_Params{link.session_id, {{"text", text}}}, &buffer, emit, data)
    if err != "" do return "", err
    answer := strings.to_string(buffer)
    if agy_string(result, "stopReason") != "end_turn" || !db.valid_text(answer) {
        return "", "Antigravity の返信が完了しませんでした。"
    }
    return strings.clone(answer), ""
}

agy_saved_session :: proc(path, model: string, count: i32, retry: bool) -> string {
    if path == "" || retry || !safe_file(path) do return ""
    raw := load_secret(path)
    defer delete(raw)
    if len(raw) == 0 || len(raw) > 1024 do return ""
    record: Agy_Saved_Session
    if json.unmarshal(raw, &record, .JSON, context.temp_allocator) != nil ||
       record.model != model || record.through != count || !preference_valid(record.id, 128, false) {
        return ""
    }
    return record.id
}

agy_reply :: proc(c: ^Call, text: string, count: i32) -> (string, string, string) {
    h := c.host
    executable := agy_executable()
    if executable == "" do return "", "", AGY_UNAVAILABLE
    cwd := agy_workspace(h.directory)
    link: Agy_Link
    defer agy_close(&link)
    if cwd == "" || !agy_open(&link, executable, cwd) do return "", "", AGY_PROTOCOL_ERROR
    if err := agy_initialize(&link); err != "" do return "", "", err
    saved_path := agy_session_path(h)
    previous := agy_saved_session(saved_path, c.preference.model, count-1, c.retry)
    if _, err := agy_session(&link, cwd, previous); err != "" do return "", "", err
    model := strings.trim_prefix(c.preference.model, AGY_PREFIX)
    answer, err := agy_prompt(&link, model, text, visible_delta, c)
    if err != "" do return "", "", err
    return answer, link.session_id, ""
}

agy_session_path :: proc(h: ^Host) -> string {
    if h.person_id == "" do return ""
    return fmt.tprintf("%s/antigravity-session.dpapi", person_dir(h.directory, h.person_id))
}
