package main

import db "../core"
import "gitbackup"
import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

Backup_Response :: struct {
    person_id, status: string,
    enabled, running: bool,
    cursor: i64,
    configuring: bool `json:"-"`,
}

Backup_Call :: struct {
    host: ^Host,
    person_id: string,
    busy: bool,
}

queue_backup :: proc(h: ^Host) {
    // Wakeups coalesce in the worker. The archive cursor is the durable queue.
    sync.sema_post(&h.backup_wake)
}

backup_status :: proc(h: ^Host, dir, id: string) -> Backup_Response {
    result, known := h.backup_results[id]
    if known do return result
    metadata, _ := profile_metadata(dir)
    return local_backup_status(dir, id, metadata.repository)
}

local_backup_status :: proc(dir, id, repository: string) -> Backup_Response {
    result := Backup_Response{person_id=id, enabled=repository != "" && gitbackup.enabled(dir)}
    result.status = "ready" if result.enabled else ("not_configured" if repository != "" else "disabled")
    if repository != "" do read_previous_backup(dir, id, &result)
    return result
}

read_previous_backup :: proc(dir, id: string, result: ^Backup_Response) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    key := load_secret(fmt.tprintf("%s/recovery.dpapi", dir))
    defer if len(key) > 0 do crypto.zero_explicit(raw_data(key), len(key))
    meta, valid := gitbackup.read_meta(dir)
    if !valid || len(key) != 32 {
        result.status = "local_error"
        return
    }
    state, readable := gitbackup.read_state(dir, id, key, meta)
    if !readable {
        result.status = "local_error"
    } else {
        result.cursor = state.cursor
        if os.exists(fmt.tprintf("%s/.git-rebind.json", dir)) do result.status = "pending_rebind"
    }
}

backup_status_text :: proc(status: gitbackup.Status) -> string {
    switch status {
    case .Disabled: return "disabled"
    case .Not_Configured: return "not_configured"
    case .Pending_Rebind: return "pending_rebind"
    case .Local_Error: return "local_error"
    case .Conflict: return "conflict"
    case .Remote_Error: return "remote_error"
    case .More: return "more"
    case .Synced: return "synced"
    case .Recovered: return "recovered"
    case .Unchanged: return "unchanged"
    }
    return "local_error"
}

backup_delta :: proc(cursor: i64, data: rawptr) -> string {
    call := cast(^Backup_Call)data
    h := call.host
    sync.mutex_lock(&h.gate)
    defer sync.mutex_unlock(&h.gate)
    if h.stopping do return ""
    change := h.person_id != call.person_id
    if change && host_busy(h) {
        call.busy = true
        return ""
    }
    if change {
        open := open_host_storage(h, call.person_id)
        result := ""
        if open {
            raw := db.conversation_archive_delta(cursor)
            if raw != nil do result = strings.clone(string(raw))
        }
        db.conversation_close()
        h.storage_ready = open_host_storage(h, h.person_id)
        return result
    }
    if !h.storage_ready do return ""
    raw := db.conversation_archive_delta(cursor)
    return strings.clone(string(raw)) if raw != nil else ""
}

record_backup :: proc(h: ^Host, response: Backup_Response) {
    if _, known := h.backup_results[response.person_id]; !known {
        response := response
        response.person_id = strings.clone(response.person_id)
        h.backup_results[response.person_id] = response
    } else {
        current := &h.backup_results[response.person_id]
        person := current.person_id
        current^ = response
        current.person_id = person
    }
}

backup_person :: proc(h: ^Host, dir, id: string) -> (more, retry_soon: bool) {
    sync.mutex_lock(&h.gate)
    if h.stopping {
        sync.mutex_unlock(&h.gate)
        return false, false
    }
    current := backup_status(h, dir, id)
    if current.configuring || !current.enabled {
        sync.mutex_unlock(&h.gate)
        return false, false
    }
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        if !current.running {
            sync.mutex_unlock(&h.gate)
            return false, false
        }
    }
    requested := current.running
    current.running = true
    current.status = "backing_up"
    record_backup(h, current)
    sync.mutex_unlock(&h.gate)
    call := Backup_Call{host=h, person_id=id}
    status: gitbackup.Status
    cursor: i64
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        offline_request :: proc(_: rawptr, _, _: string, _: []byte) -> gitbackup.Response { return {503, nil} }
        status, cursor = gitbackup.run_with_transport(dir, id, backup_delta, &call, {offline_request, nil})
        current.status = "offline" if status == .Remote_Error else backup_status_text(status)
    } else {
        status, cursor = gitbackup.run(dir, id, backup_delta, &call)
        current.status = backup_status_text(status)
    }
    if call.busy do current.status = "waiting"
    if !call.busy do current.cursor = cursor
    current.running = call.busy && requested
    sync.mutex_lock(&h.gate)
    record_backup(h, current)
    sync.mutex_unlock(&h.gate)
    return status == .More && !call.busy, current.running
}

process_backup :: proc(h: ^Host) {
    for {
        defer free_all(context.temp_allocator)
        sync.mutex_lock(&h.gate)
        stopping := h.stopping
        sync.mutex_unlock(&h.gate)
        if stopping do return
        root := fmt.tprintf("%s/people", h.directory)
        keep_working, retry_soon := false, false
        if directory_exists(root) {
            directory, err := os.open(root)
            if err == nil {
                entries, read_err := os.read_directory(directory, -1, context.temp_allocator)
                os.close(directory)
                if read_err == nil {
                    for entry in entries {
                        id := entry.name
                        if entry.type != .Directory || !db.person_uuid_valid(id) do continue
                        dir := person_dir(h.directory, id)
                        if !gitbackup.enabled(dir) do continue
                        more, pending := backup_person(h, dir, id)
                        keep_working ||= more
                        retry_soon ||= pending
                    }
                }
            }
        }
        if !keep_working {
            timeout := time.Second if retry_soon else time.Minute
            sync.sema_wait_with_timeout(&h.backup_wake, timeout)
            for sync.sema_wait_with_timeout(&h.backup_wake, 0) {}
        }
    }
}
