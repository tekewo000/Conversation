package main

import db "../core"
import "gitbackup"
import "rag"
import ws "transport"
import "core:crypto"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"

SELECTED_FILE :: "selected-person"
NONCE_WINDOW :: 90

consume_nonce :: proc(nonce: string, seconds: i64, data: rawptr) -> bool {
    now := time.to_unix_seconds(time.now())
    if seconds < now-NONCE_WINDOW || seconds > now+NONCE_WINDOW do return false
    h := cast(^Host)data
    sync.mutex_lock(&h.gate)
    defer sync.mutex_unlock(&h.gate)
    root := fmt.tprintf("%s/pair-nonces", h.directory)
    if !safe_directory(root) do return false
    if h.nonce_pruned == 0 || now-h.nonce_pruned >= 60 {
        directory, err := os.open(root)
        if err != nil do return false
        entries, read_err := os.read_directory(directory, -1, context.temp_allocator)
        os.close(directory)
        if read_err != nil do return false
        for entry in entries {
            if entry.type != .Regular || !lower_hex(entry.name, 64) do continue
            stamp, valid := strconv.parse_i64(entry.name[:16], 16)
            if valid && stamp < now-NONCE_WINDOW do os.remove(fmt.tprintf("%s/%s", root, entry.name))
        }
        h.nonce_pruned = now
    }
    return write_atomic(fmt.tprintf("%s/%s", root, nonce), []byte{1})
}

host_busy :: proc(h: ^Host) -> bool {
    return h.replying || h.extracting || h.indexing || h.lookups != 0
}

scoped :: proc(c: ^Call, req: Request) -> bool {
    h := c.host
    return h.storage_ready && h.person_id == req.person_id && (h.person_id == "" || c.auth == .Mutual)
}

open_host_storage :: proc(h: ^Host, id: string) -> bool {
    if id == "" do return open_storage(h.directory)
    directory := person_dir(h.directory, id)
    if !db.person_uuid_valid(id) || !directory_exists(directory) ||
       !safe_file(fmt.tprintf("%s/database.dpapi", directory)) ||
       !safe_file(fmt.tprintf("%s/conversation.sqlite3", directory)) ||
       !open_storage(directory) {
        return false
    }
    statement := db.prepare("SELECT person_id FROM person_profiles WHERE slot=1")
    valid := statement != nil && db.sqlite3_step(statement) == 100 && string(db.sqlite3_column_text(statement, 0)) == id
    if statement != nil do db.sqlite3_finalize(statement)
    if !valid do db.conversation_close()
    return valid
}

activate_person :: proc(h: ^Host, id: string) -> string {
    if !db.person_uuid_valid(id) || profile_status(h, id).state != "active" do return "This person has not completed migration."
    if id == h.person_id && h.storage_ready do return ""
    if host_busy(h) do return "The PC is working. Retry the selection after it finishes."
    previous := h.person_id
    if !open_host_storage(h, id) ||
       !write_atomic(fmt.tprintf("%s/%s", h.directory, SELECTED_FILE), transmute([]byte)id, true, true) {
        db.conversation_close()
        h.storage_ready = open_host_storage(h, previous)
        return "Could not open or remember the selected person."
    }
    h.person_id = strings.clone(id)
    delete(previous)
    h.storage_ready = true
    if h.semantic do rag.reset(&h.index)
    h.memory_error = ""
    sync.sema_post(&h.memory_wake)
    sync.sema_post(&h.index_wake)
    queue_backup(h)
    return ""
}

Draft_State :: struct {
    draft, attachments: string,
    image_mode: bool,
}

read_draft :: proc(dir, id: string, key: []byte) -> (object: json.Object, draft: Draft_State, ok: bool) {
    meta, found := profile_metadata(dir)
    if !found do return
    draft.image_mode = meta.image_mode
    path := fmt.tprintf("%s/state.json", dir)
    if !os.exists(path) {
        return make(json.Object, 3, context.temp_allocator), draft, true
    }
    if !safe_file(path) do return
    encoded, err := os.read_entire_file(path, context.allocator)
    defer delete(encoded)
    if err != nil || len(encoded) > FILE_MAX do return
    raw, verified := gitbackup.data_open(key, id, "file", "state.json", encoded)
    defer delete(raw)
    defer if len(raw) > 0 do crypto.zero_explicit(raw_data(raw), len(raw))
    if !verified || json.unmarshal(raw, &object, .JSON, context.temp_allocator) != nil do return
    value, _ := object["draft"].(json.String)
    attachments, _ := object["attachments"].(json.String)
    if mode, has_mode := object["image_mode"].(json.Boolean); has_mode do draft.image_mode = bool(mode)
    draft.draft, draft.attachments = string(value), string(attachments)
    return object, draft, true
}

draft_request :: proc(dir, id: string, req: Request) -> (Draft_State, string) {
    key := load_secret(fmt.tprintf("%s/recovery.dpapi", dir))
    defer delete(key)
    defer if len(key) > 0 do crypto.zero_explicit(raw_data(key), len(key))
    if len(key) != 32 do return {}, "Cannot read the person's data key."
    object, draft, ok := read_draft(dir, id, key)
    if !ok do return {}, "Could not read the saved draft."
    if req.op == "draft_get" do return draft, ""
    if req.compare_draft && draft != (Draft_State{req.base_draft, req.base_attachments, req.base_image_mode}) {
        return draft, "The saved draft changed. Refresh it before saving again."
    }
    if len(req.draft)+len(req.attachments) > db.MAX_MESSAGE_BYTES ||
       strings.contains_rune(req.draft, 0) || strings.contains_rune(req.attachments, 0) {
        return draft, "The draft exceeds the message limit."
    }
    draft = Draft_State{req.draft, req.attachments, req.image_mode}
    object["draft"] = json.String(draft.draft)
    object["attachments"] = json.String(draft.attachments)
    object["image_mode"] = json.Boolean(draft.image_mode)
    raw, err := json.marshal(object)
    defer delete(raw)
    defer if len(raw) > 0 do crypto.zero_explicit(raw_data(raw), len(raw))
    if err != nil do return {}, "Could not serialize the draft."
    sealed, encrypted := gitbackup.data_seal(key, id, "file", "state.json", raw)
    defer delete(sealed)
    if !encrypted || !write_atomic(fmt.tprintf("%s/state.json", dir), sealed, false, true) do return {}, "Could not save the draft."
    return draft, ""
}

Asset_Response :: struct {
    file, data: string,
    offset, next, size: i64,
    done: bool,
}

asset_request :: proc(dir, id: string, req: Request) -> (Asset_Response, string) {
    result := Asset_Response{file=req.file, offset=req.offset}
    _, _, media := media_name(req.file)
    if !media && (req.op != "asset_get" || req.file != "icon.png") do return result, "Invalid asset name."
    target := fmt.tprintf("%s/%s", dir, req.file)
    if req.op == "asset_get" {
        if !safe_file(target) do return result, "The asset is unavailable."
        file, err := os.open(target)
        if err != nil do return result, "Cannot open the asset."
        defer os.close(file)
        size, stat_err := os.file_size(file)
        if stat_err != nil || size <= 0 || size > transfer_limit(req.file) || req.offset < 0 || req.offset >= size {
            return result, "Invalid asset offset."
        }
        part := make([]byte, min(size-req.offset, UPLOAD_CHUNK), context.temp_allocator)
        if n, read_err := os.read_at(file, part, req.offset); read_err != nil || n != len(part) do return result, "Cannot read the asset."
        result.data = base64.encode(part, allocator=context.temp_allocator)
        result.size = size
        result.next = req.offset+i64(len(part))
        result.done = result.next == size
        return result, ""
    }
    if !lower_hex(req.sha256, 64) || req.size <= 0 || req.size > transfer_limit(req.file) {
        return result, "Invalid asset digest or size."
    }
    part, err := base64.decode(req.data, allocator=context.temp_allocator)
    if err != nil || req.offset < 0 || req.offset % UPLOAD_CHUNK != 0 ||
       len(part) == 0 || i64(len(part)) != min(req.size-req.offset, UPLOAD_CHUNK) {
        return result, "Invalid asset chunk."
    }
    result.offset = req.offset+i64(len(part))
    result.next, result.size = result.offset, req.size
    if safe_file(target) {
        // Android can seal the same content again with a different nonce.
        // The verified content-addressed file remains authoritative.
        result.done = result.offset == req.size
        return result, ""
    }
    stage := fmt.tprintf("%s/asset-uploads", dir)
    if !safe_directory(stage) do return result, "Cannot create the asset upload directory."
    upload := fmt.tprintf("%s/%s", stage, req.sha256)
    if !write_chunk(upload, req.offset, req.size, part, transfer_limit(req.file)) do return result, "Cannot save the asset chunk."
    if result.offset != req.size do return result, ""
    file, verified := read_upload(upload, req.size, transfer_limit(req.file), req.sha256)
    defer delete(file)
    key := load_secret(fmt.tprintf("%s/recovery.dpapi", dir))
    defer delete(key)
    defer if len(key) > 0 do crypto.zero_explicit(raw_data(key), len(key))
    if !verified || len(key) != 32 || !restore_asset(dir, id, req.file, file, key) do return result, "Cannot verify the asset."
    os.remove_all(upload)
    result.done = true
    return result, ""
}

send_json :: proc(c: ^Call, result: any) -> bool {
    data, err := json.marshal(result, allocator=context.temp_allocator)
    if err != nil do return event(c, "error", "Could not encode the response.")
    return ws.frame(c.socket, string(data))
}

dispatch_profile :: proc(c: ^Call, req: Request) -> bool {
    h := c.host
    sync.mutex_lock(&h.gate)
    switch req.op {
    case "profile_status", "migration_begin", "migration_chunk", "migration_prepare", "migration_commit", "migration_abort":
        result, error := migration_request(h, req)
        sync.mutex_unlock(&h.gate)
        if error != "" do return event(c, "error", error)
        return send_json(c, result)
    case "person_activate":
        error := activate_person(h, req.person_id)
        result := profile_status(h, req.person_id) if error == "" else Migration_Response{}
        sync.mutex_unlock(&h.gate)
        if error != "" do return event(c, "error", error)
        return send_json(c, result)
    }
    if !db.person_uuid_valid(req.person_id) || !scoped(c, req) {
        sync.mutex_unlock(&h.gate)
        return event(c, "error", "Select the migrated person first.")
    }
    dir := person_dir(h.directory, req.person_id)
    switch req.op {
    case "draft_get", "draft_put":
        result, error := draft_request(dir, req.person_id, req)
        sync.mutex_unlock(&h.gate)
        if error != "" do return event(c, "error", error)
        return send_json(c, result)
    case "asset_get", "asset_put":
        result, error := asset_request(dir, req.person_id, req)
        sync.mutex_unlock(&h.gate)
        if error != "" do return event(c, "error", error)
        return send_json(c, result)
    case "backup_status", "backup_run":
        result := backup_status(h, dir, req.person_id)
        if req.op == "backup_run" && result.enabled && !#config(CONVERSATION_OFFLINE_TEST, false) {
            result.running = true
            record_backup(h, result)
            queue_backup(h)
        }
        sync.mutex_unlock(&h.gate)
        return send_json(c, result)
    case "profile_edit", "note":
        id: i64
        failure := "Could not save the change."
        text := strings.clone_to_cstring(req.text, context.temp_allocator)
        if !h.replying {
            if req.op == "profile_edit" && db.conversation_edit_profile(text) {
                id = i64(db.conversation_message_count())
                failure = ""
                sync.sema_post(&h.index_wake)
            } else if req.op == "note" && req.after == db.conversation_message_count() {
                id = db.conversation_add_note(strings.clone_to_cstring(req.kind, context.temp_allocator), text)
                if id > 0 {
                    failure = ""
                    sync.sema_post(&h.memory_wake)
                }
            }
        }
        if failure == "" do queue_backup(h)
        sync.mutex_unlock(&h.gate)
        return event(c, "done" if failure == "" else "error", failure, id)
    case "episode_children", "memories":
        text := strings.clone_to_cstring(req.text, context.temp_allocator)
        raw := db.conversation_memories(text) if req.op == "memories" else db.conversation_episode_children(text)
        result := strings.clone(string(raw), context.temp_allocator) if raw != nil else ""
        sync.mutex_unlock(&h.gate)
        if result == "" do return event(c, "error", "Could not read the saved material.")
        return ws.frame(c.socket, result)
    }
    sync.mutex_unlock(&h.gate)
    return event(c, "error", "Unknown operation.")
}
