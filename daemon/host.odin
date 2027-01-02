package main

import db "../core"
import "provider"
import "rag"
import "session"
import ws "transport"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// The core has one DB and borrowed result buffers. Only hold gate for DB
// operations and constructing the owned data passed to the next stage.
Host :: struct {
    directory, model, memory_model, token, endpoint, person_id: string,
    gate: sync.Mutex,
    replying, extracting, indexing, stopping: bool,
    storage_ready: bool,
    memory_error: string,
    clients, lookups: int,
    nonce_pruned: i64,
    client_sockets: [4]Client_Socket,
    memory_wake, index_wake, backup_wake: sync.Sema,
    backup_results: map[string]Backup_Response,
    upload_manifest: Manifest_Cache,
    semantic: bool,
    index: rag.Index,
    request: session.Backend,
    preferences: Preferences,
}

Client_Socket :: struct {
    socket: net.TCP_Socket,
    active: bool,
}

Call :: struct {
    host: ^Host,
    socket: net.TCP_Socket,
    auth: ws.Auth,
    disconnected, memory, streaming, retry: bool,
    final_delta, cache_key: string,
    preference: Model_Preference,
}

Request :: struct {
    op, person_id, migration_id, file, data, sha256, kind: string,
    after: i32,
    offset, size: i64,
    text, draft, attachments, base_draft, base_attachments: string,
    image_mode, base_image_mode, compare_draft, refresh_models: bool,
}

// The streaming protocol reports only visible content. A saved receipt means
// the prompt is durable even if this connection disappears before "done".
event :: proc(c: ^Call, kind: string, text := "", id: i64 = 0) -> bool {
    if c.disconnected do return false
    data, err := json.marshal(struct {event, text: string, id: i64}{kind, text, id})
    defer delete(data)
    c.disconnected = err != nil || !ws.frame(c.socket, string(data))
    return !c.disconnected
}

visible_delta :: proc(delta: string, data: rawptr) {
    c := cast(^Call)data
    if c.streaming {
        event(c, "delta", delta)
    } else {
        // A response without SSE may emit a final suffix during commit.
        // Send it after releasing the database lock.
        c.final_delta = strings.clone(delta, context.temp_allocator)
    }
}

chatgpt :: proc(instructions, input_json: string, on_delta: session.Emit, data: rawptr) -> (string, string) {
    c := cast(^Call)data
    selected := c.preference
    return provider.request(c.host.directory, selected.model, instructions, input_json, on_delta, data, selected.effort, selected.fast, c.cache_key)
}

unlocked_request :: proc(instructions, input_json: string, on_delta: session.Emit, data: rawptr) -> (string, string) {
    c := cast(^Call)data
    if c.memory do c.preference = request_preference(c.host, true)
    c.cache_key = "" if c.memory || c.host.person_id == "" else fmt.tprintf("conv:%s", c.host.person_id)
    sync.mutex_unlock(&c.host.gate)
    defer sync.mutex_lock(&c.host.gate)
    c.streaming = true
    defer c.streaming = false
    return c.host.request(instructions, input_json, on_delta, data)
}

// Called with the DB lock held. Both query and snapshot outlive the borrowed
// core buffer, including while other clients read history during inference.
retrieve :: proc(h: ^Host, text: string) -> string {
    query := session.query(text)
    defer delete(query)
    ids: string
    if h.semantic {
        h.lookups += 1
        sync.mutex_unlock(&h.gate)
        ids = rag.candidates(&h.index, query)
        sync.mutex_lock(&h.gate)
        h.lookups -= 1
    }
    defer if ids != "" do delete(ids)
    key := strings.clone_to_cstring(query, context.temp_allocator)
    candidates := strings.clone_to_cstring(ids if ids != "" else "[]", context.temp_allocator)
    result := db.conversation_context_semantic(key, candidates)
    if result == nil do return ""
    return strings.clone(string(result), context.temp_allocator)
}

last_user :: proc(count: i32) -> string {
    if count == 0 || !db.conversation_load_window(count-1, 1) ||
       string(db.conversation_message_role(count-1)) != "user" ||
       string(db.conversation_message_annotation(count-1)) != "" {
        return ""
    }
    return strings.clone(string(db.conversation_message_text(count-1)), context.temp_allocator)
}

turn :: proc(c: ^Call, req: Request) -> bool {
    h := c.host
    sync.mutex_lock(&h.gate)
    if !scoped(c, req) {
        sync.mutex_unlock(&h.gate)
        return event(c, "error", "Select the migrated person before sending a message.")
    }
    count := db.conversation_message_count()
    if h.replying || req.after != count {
        sync.mutex_unlock(&h.gate)
        return event(c, "resync", "", i64(count))
    }
    text := req.text
    pending := last_user(count)
    if req.op == "retry" {
        text = pending
    } else if pending != "" {
        sync.mutex_unlock(&h.gate)
        return event(c, "retry_required", "", i64(count))
    }
    if !db.valid_text(text) || (req.op == "retry" && req.text != "") {
        sync.mutex_unlock(&h.gate)
        return event(c, "error", "Invalid message or no pending reply.")
    }
    c.preference = request_preference(h, false)
    use_agy := strings.has_prefix(c.preference.model, AGY_PREFIX)
    h.replying = true
    parts: json.Array
    if h.person_id != "" {
        directory, person := person_dir(h.directory, h.person_id), h.person_id
        sync.mutex_unlock(&h.gate)
        attachment_error: string
        parts, attachment_error = attachment_parts(directory, person, text)
        sync.mutex_lock(&h.gate)
        if attachment_error != "" {
            h.replying = false
            sync.mutex_unlock(&h.gate)
            return event(c, "error", attachment_error, i64(count))
        }
    }
    if use_agy && len(parts) > 0 {
        h.replying = false
        sync.mutex_unlock(&h.gate)
        return event(c, "error", AGY_ATTACHMENT_ERROR, i64(count))
    }
    if req.op == "send" {
        if db.conversation_add_message("user", strings.clone_to_cstring(text, context.temp_allocator)) <= 0 {
            h.replying = false
            sync.mutex_unlock(&h.gate)
            return event(c, "error", "Could not save the message.")
        }
        queue_backup(h)
        count += 1
    }
    c.retry = req.op == "retry"
    c.final_delta = ""
    sync.mutex_unlock(&h.gate)
    event(c, "saved", "", i64(count))
    sync.mutex_lock(&h.gate)
    err: string
    if use_agy {
        err = turn_agy(c, text, count)
    } else {
        snapshot := retrieve(h, text)
        err = "Unable to prepare the reply."
        if snapshot != "" do err = session.reply(text, snapshot, unlocked_request, visible_delta, c, parts)
    }
    h.replying = false
    total := db.conversation_message_count()
    sync.mutex_unlock(&h.gate)
    if err != "" do return event(c, "error", err, i64(total))
    sync.sema_post(&h.memory_wake)
    queue_backup(h)
    if c.final_delta != "" do event(c, "delta", c.final_delta)
    return event(c, "done", "", i64(total))
}

// The DB gate is held by the caller and released while ACP is running.
turn_agy :: proc(c: ^Call, text: string, count: i32) -> string {
    h := c.host
    sync.mutex_unlock(&h.gate)
    c.streaming = true
    answer, session_id, err: string
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        answer = strings.clone("Antigravity のオフライン返信。")
        visible_delta(answer, c)
    } else {
        answer, session_id, err = agy_reply(c, text, count)
    }
    c.streaming = false
    sync.mutex_lock(&h.gate)
    if err != "" do return err
    defer delete(answer)
    if db.conversation_add_message("assistant", strings.clone_to_cstring(answer, context.temp_allocator)) <= 0 {
        return string(db.conversation_error())
    }
    if path := agy_session_path(h); path != "" && session_id != "" && (!os.exists(path) || safe_file(path)) {
        record := Agy_Saved_Session{session_id, c.preference.model, db.conversation_message_count()}
        bytes, encode_error := json.marshal(record, allocator=context.temp_allocator)
        if encode_error == nil do _ = write_atomic(path, bytes, secret=true, replace=true)
    }
    return ""
}

process_memory :: proc(h: ^Host) {
    call := Call{host=h, memory=true}
    backoff := 30*time.Second
    for {
        defer free_all(context.temp_allocator)
        sync.mutex_lock(&h.gate)
        if h.stopping { sync.mutex_unlock(&h.gate); return }
        if !h.storage_ready || db.scalar("SELECT EXISTS(SELECT 1 FROM jobs WHERE processed=0)") <= 0 {
            h.memory_error = ""
            sync.mutex_unlock(&h.gate)
            sync.sema_wait(&h.memory_wake)
            continue
        }
        h.extracting = true
        err := session.extract(unlocked_request, &call)
        h.extracting = false
        h.memory_error = err
        sync.mutex_unlock(&h.gate)
        if err != "" {
            fmt.eprintln("Memory extraction pending. Retrying with backoff.")
            sync.sema_wait_with_timeout(&h.memory_wake, backoff)
            backoff = min(2*backoff, 30*time.Minute)
        } else {
            backoff = 30*time.Second
            queue_backup(h)
            if h.semantic do sync.sema_post(&h.index_wake)
        }
    }
}

process_index :: proc(h: ^Host) {
    for {
        defer free_all(context.temp_allocator)
        batch: rag.Batch
        sync.mutex_lock(&h.gate)
        if h.stopping { sync.mutex_unlock(&h.gate); return }
        h.indexing = h.storage_ready && rag.read_batch(&h.index, &batch)
        active := h.indexing
        sync.mutex_unlock(&h.gate)
        if !active {
            sync.sema_wait(&h.index_wake)
        } else {
            applied := rag.apply_batch(&h.index, &batch)
            sync.mutex_lock(&h.gate)
            h.indexing = false
            sync.mutex_unlock(&h.gate)
            if !applied {
                fmt.eprintln("Index update pending. Lexical search remains available.")
                sync.sema_wait_with_timeout(&h.index_wake, time.Minute)
            }
        }
    }
}

dispatch :: proc(c: ^Call, body: string) -> bool {
    req: Request
    if !db.snapshot_tokens_valid(transmute([]byte)body, 1) ||
       json.unmarshal_string(body, &req, .JSON, context.temp_allocator) != nil ||
       len(req.text) > (db.PROFILE_PAYLOAD_MAX if req.op == "profile_edit" else db.MAX_MESSAGE_BYTES) ||
       strings.contains_rune(req.text, 0) || strings.contains_rune(req.op, 0) {
        return event(c, "error", "Invalid request.")
    }
    h := c.host
    switch req.op {
    case "send", "retry": return turn(c, req)
    case "settings_get", "settings_set": return dispatch_preferences(c, req.op, body, req.refresh_models)
    case "profile_status", "migration_begin", "migration_chunk", "migration_prepare", "migration_commit", "migration_abort",
         "person_activate", "profile_edit", "episode_children", "memories", "note", "draft_get", "draft_put", "asset_get",
         "asset_put", "backup_status", "backup_run":
        if c.auth != .Mutual do return event(c, "error", "This operation requires mutual pairing.")
        return dispatch_profile(c, req)
    case "history", "recall", "status":
        sync.mutex_lock(&h.gate)
        if !scoped(c, req) {
            sync.mutex_unlock(&h.gate)
            return event(c, "error", "Select the migrated person before reading history.")
        }
        result: string
        switch req.op {
        case "history": result = ws.history_json(req.after)
        case "recall": result = retrieve(h, req.text)
        case "status":
            data, err := json.marshal(struct {
                total: i32,
                replying, extracting, semantic, indexing, pending_reply: bool,
                memory_error: string,
            }{db.conversation_message_count(), h.replying, h.extracting, h.semantic, h.indexing,
              last_user(db.conversation_message_count()) != "", h.memory_error}, allocator=context.temp_allocator)
            if err == nil do result = string(data)
        }
        sync.mutex_unlock(&h.gate)
        if result == "" do return event(c, "error", "Unable to read conversation.")
        return ws.frame(c.socket, result)
    case: return event(c, "error", "Unknown request.")
    }
}

close_client :: proc(h: ^Host, slot: int) {
    sync.mutex_lock(&h.gate)
    defer sync.mutex_unlock(&h.gate)
    net.close(h.client_sockets[slot].socket)
    h.client_sockets[slot] = {}
    h.clients -= 1
}

interrupt_clients :: proc(h: ^Host) {
    sync.mutex_lock(&h.gate)
    defer sync.mutex_unlock(&h.gate)
    h.stopping = true
    for client in h.client_sockets {
        if client.active do net.shutdown(client.socket, .Both)
    }
}

client :: proc(h: ^Host, slot: int) {
    socket := h.client_sockets[slot].socket
    defer close_client(h, slot)
    if net.set_option(socket, .Receive_Timeout, 5*time.Second) != nil ||
       net.set_option(socket, .Send_Timeout, 5*time.Second) != nil {
        return
    }
    auth := ws.upgrade(socket, h.token, h.endpoint, consume_nonce, h)
    if auth == .None do return
    if net.set_option(socket, .Receive_Timeout, 90*time.Second) != nil do return
    c := Call{host=h, socket=socket, auth=auth}
    for {
        defer free_all(context.temp_allocator)
        body := ws.request_frame(socket)
        if body == "" || !dispatch(&c, body) do break
    }
    if !c.disconnected do ws.frame(socket, "\x03\xe8", 8)
}

listen :: proc(h: ^Host, listener: net.TCP_Socket) {
    memory := thread.create_and_start_with_poly_data(h, process_memory)
    backup := thread.create_and_start_with_poly_data(h, process_backup)
    indexer: ^thread.Thread
    if h.semantic do indexer = thread.create_and_start_with_poly_data(h, process_index)
    for {
        socket, _, err := net.accept_tcp(listener, {no_delay=true})
        if err != nil do break
        sync.mutex_lock(&h.gate)
        slot := -1
        stopping := h.stopping
        if !stopping {
            for &entry, i in h.client_sockets {
                if entry.active do continue
                entry = {socket, true}
                slot = i
                h.clients += 1
                break
            }
        }
        sync.mutex_unlock(&h.gate)
        if slot < 0 {
            net.close(socket)
            if stopping do break
            continue
        }
        if thread.create_and_start_with_poly_data2(h, slot, client, self_cleanup=true) == nil do close_client(h, slot)
    }
    interrupt_clients(h)
    for {
        sync.mutex_lock(&h.gate)
        idle := h.clients == 0
        sync.mutex_unlock(&h.gate)
        if idle do break
        time.sleep(10*time.Millisecond)
    }
    sync.sema_post(&h.memory_wake)
    sync.sema_post(&h.index_wake)
    sync.sema_post(&h.backup_wake)
    thread.join(memory)
    thread.destroy(memory)
    thread.join(backup)
    thread.destroy(backup)
    if indexer != nil { thread.join(indexer); thread.destroy(indexer) }
}
