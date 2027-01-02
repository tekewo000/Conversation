package main

import db "../core"
import "provider"
import ws "transport"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:time"
import "core:unicode/utf8"

SETTINGS_FILE :: "model-settings.json"
SETTINGS_LIMIT :: 8192
SETTINGS_CONFLICT :: "Settings changed. Reload and try again."
SETTINGS_INVALID :: "Provide both models, Effort values, Fast settings, and the settings revision."
SETTINGS_USAGE_URL :: "https://chatgpt.com/settings/usage"

Model_Preference :: struct {
    model, effort: string,
    fast: bool,
}

Preference_Record :: struct {
    revision, reply_model, reply_effort, memory_model, memory_effort: string,
    reply_fast, memory_fast: bool,
}

Preference_Response :: struct {
    using _: Preference_Record,
    models: []provider.Model,
    usage: string `json:",omitempty"`,
    antigravity_models: []provider.Model,
    antigravity_status: string `json:",omitempty"`,
}

Preferences :: struct {
    gate: sync.Mutex,
    allocator: mem.Allocator,
    record: Preference_Record,
    catalog: []provider.Model,
    catalog_request: bool,
    last_refresh: time.Tick,
    agy_catalog: []provider.Model,
    agy_status: string,
    agy_refreshing: bool,
    agy_last_refresh: time.Tick,
}

OFFLINE_MODELS := [?]provider.Model{
    {"offline-test", "Offline test", []string{"low", "medium", "high", "xhigh"}, true},
    {"offline-test-secondary", "Offline test secondary", []string{"low", "high"}, true},
    {"offline-test-standard", "Offline test standard", []string{}, false},
}

OFFLINE_AGY_MODELS := [?]provider.Model{
    {id="agy:test-low", label="Antigravity · Test (Low)"},
}

preference_path :: proc(h: ^Host) -> string {
    return fmt.tprintf("%s/%s", h.directory, SETTINGS_FILE)
}

preference_valid :: proc(value: string, limit: int, optional: bool) -> bool {
    if value == "" do return optional
    if len(value) > limit || !utf8.valid_string(value) || strings.trim_space(value) != value do return false
    for octet in transmute([]byte)value {
        if octet < ' ' || octet == 127 do return false
    }
    return true
}

parse_preferences :: proc(raw: string) -> (record: Preference_Record, ok: bool) {
    if len(raw) > SETTINGS_LIMIT || !db.snapshot_tokens_valid(transmute([]byte)raw, 1) do return
    parser := json.make_parser(raw, .JSON, allocator=context.temp_allocator)
    parsed, parse_err := json.parse_value(&parser)
    object, valid := parsed.(json.Object)
    if parse_err != nil || parser.curr_token.kind != .EOF || !valid do return
    revision, revision_ok := object["revision"].(string)
    reply_model, reply_model_ok := object["reply_model"].(string)
    reply_effort, reply_effort_ok := object["reply_effort"].(string)
    reply_fast, reply_fast_ok := object["reply_fast"].(bool)
    memory_model, memory_model_ok := object["memory_model"].(string)
    memory_effort, memory_effort_ok := object["memory_effort"].(string)
    memory_fast, memory_fast_ok := object["memory_fast"].(bool)
    if !revision_ok || !reply_model_ok || !reply_effort_ok || !reply_fast_ok ||
       !memory_model_ok || !memory_effort_ok || !memory_fast_ok || len(revision) > 20 ||
       !preference_valid(reply_model, 512, false) || !preference_valid(reply_effort, 128, true) ||
       !preference_valid(memory_model, 512, false) || !preference_valid(memory_effort, 128, true) {
        return
    }
    if strings.has_prefix(memory_model, AGY_PREFIX) ||
       (strings.has_prefix(reply_model, AGY_PREFIX) && (reply_effort != "" || reply_fast)) {
        return
    }
    return {revision, reply_model, reply_effort, memory_model, memory_effort, reply_fast, memory_fast}, true
}

copy_preference_record :: proc(record: Preference_Record, allocator: mem.Allocator) -> Preference_Record {
    copy := record
    copy.revision = strings.clone(record.revision, allocator)
    copy.reply_model = strings.clone(record.reply_model, allocator)
    copy.reply_effort = strings.clone(record.reply_effort, allocator)
    copy.memory_model = strings.clone(record.memory_model, allocator)
    copy.memory_effort = strings.clone(record.memory_effort, allocator)
    return copy
}

delete_preference_record :: proc(record: Preference_Record, allocator: mem.Allocator) {
    delete(record.revision, allocator)
    delete(record.reply_model, allocator)
    delete(record.reply_effort, allocator)
    delete(record.memory_model, allocator)
    delete(record.memory_effort, allocator)
}

initialize_preferences :: proc(h: ^Host) -> string {
    p := &h.preferences
    p.allocator = context.allocator
    path := preference_path(h)
    if !os.exists(path) {
        memory_model := h.memory_model if h.memory_model != "" else h.model
        when #config(CONVERSATION_OFFLINE_TEST, false) {
            if h.model == "" do h.model = OFFLINE_MODELS[0].id
            if memory_model == "" do memory_model = OFFLINE_MODELS[0].id
        }
        p.record = copy_preference_record({reply_model=h.model, memory_model=memory_model}, p.allocator)
        return ""
    }
    READ_ERROR :: "Could not read the saved model settings."
    if !safe_file(path) do return READ_ERROR
    file, err := os.open(path)
    if err != nil do return READ_ERROR
    defer os.close(file)
    size, size_err := os.file_size(file)
    if size_err != nil || size <= 0 || size > SETTINGS_LIMIT do return READ_ERROR
    data, read_err := os.read_entire_file(file, context.temp_allocator)
    if read_err != nil do return READ_ERROR
    record, valid := parse_preferences(string(data))
    revision, number := strconv.parse_u64(record.revision, 10)
    if !valid || !number || revision == 0 do return READ_ERROR
    p.record = copy_preference_record(record, p.allocator)
    return ""
}

close_preferences :: proc(h: ^Host) {
    p := &h.preferences
    delete_preference_record(p.record, p.allocator)
    provider.close_catalog(p.catalog, p.allocator)
    provider.close_catalog(p.agy_catalog, p.allocator)
    p.record = {}
    p.catalog = nil
}

preferences_revision :: proc(h: ^Host) -> string {
    p := &h.preferences
    sync.mutex_lock(&p.gate)
    defer sync.mutex_unlock(&p.gate)
    return strings.clone(p.record.revision)
}

role_preference :: proc(record: Preference_Record, memory: bool) -> Model_Preference {
    if memory do return {record.memory_model, record.memory_effort, record.memory_fast}
    return {record.reply_model, record.reply_effort, record.reply_fast}
}

request_preference :: proc(h: ^Host, memory: bool) -> Model_Preference {
    p := &h.preferences
    sync.mutex_lock(&p.gate)
    defer sync.mutex_unlock(&p.gate)
    selected := role_preference(p.record, memory)
    selected.model = strings.clone(selected.model, context.temp_allocator)
    selected.effort = strings.clone(selected.effort, context.temp_allocator)
    return selected
}

// Callers hold the preferences mutex while borrowing the catalog.
available_models :: proc(p: ^Preferences) -> []provider.Model {
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        return OFFLINE_MODELS[:]
    } else {
        if len(p.catalog) > 0 do return p.catalog
        // Before sign-in, retain existing selections even if the catalog cannot be loaded.
        models := make([dynamic]provider.Model, 0, 2, context.temp_allocator)
        for role_index in 0..<2 {
            memory := role_index == 1
            role := role_preference(p.record, memory)
            if role.model == "" || strings.has_prefix(role.model, AGY_PREFIX) do continue
            if len(models) > 0 && models[0].id == role.model {
                models[0].fast ||= role.fast
                if role.effort != "" && !slice.contains(models[0].efforts, role.effort) {
                    efforts := make([]string, len(models[0].efforts)+1, context.temp_allocator)
                    copy(efforts, models[0].efforts)
                    efforts[len(efforts)-1] = role.effort
                    models[0].efforts = efforts
                }
                continue
            }
            efforts := make([]string, int(role.effort != ""), context.temp_allocator)
            if len(efforts) > 0 do efforts[0] = role.effort
            append(&models, {role.model, role.model, efforts, role.fast})
        }
        return models[:]
    }
}

preference_json :: proc(p: ^Preferences) -> (string, string) {
    usage := SETTINGS_USAGE_URL if len(p.catalog) > 0 else ""
    agy := available_agy_models(p)
    if strings.has_prefix(p.record.reply_model, AGY_PREFIX) &&
       !preference_supported(role_preference(p.record, false), agy) {
        with_saved := make([]provider.Model, len(agy)+1, context.temp_allocator)
        copy(with_saved, agy)
        with_saved[len(agy)] = {id=p.record.reply_model, label=fmt.tprintf("Antigravity · %s（現在は利用不可）", strings.trim_prefix(p.record.reply_model, AGY_PREFIX))}
        agy = with_saved
    }
    data, err := json.marshal(Preference_Response{p.record, available_models(p), usage, agy, p.agy_status})
    if err != nil do return "", "Could not encode the model settings."
    return string(data), ""
}

available_agy_models :: proc(p: ^Preferences) -> []provider.Model {
    when #config(CONVERSATION_OFFLINE_TEST, false) do return OFFLINE_AGY_MODELS[:]
    return p.agy_catalog
}

refresh_agy_catalog :: proc(h: ^Host) {
    when !#config(CONVERSATION_OFFLINE_TEST, false) {
        p := &h.preferences
        sync.mutex_lock(&p.gate)
        if p.agy_refreshing || (p.agy_last_refresh != {} && time.tick_since(p.agy_last_refresh) < 5*time.Second) {
            sync.mutex_unlock(&p.gate)
            return
        }
        p.agy_refreshing = true
        sync.mutex_unlock(&p.gate)
        catalog, err := agy_read_catalog(h.directory, p.allocator)
        sync.mutex_lock(&p.gate)
        defer sync.mutex_unlock(&p.gate)
        provider.close_catalog(p.agy_catalog, p.allocator)
        p.agy_catalog = catalog
        p.agy_status = err
        p.agy_last_refresh = time.tick_now()
        p.agy_refreshing = false
    }
}

refresh_catalog :: proc(h: ^Host, explicit: bool) {
    when !#config(CONVERSATION_OFFLINE_TEST, false) {
        p := &h.preferences
        sync.mutex_lock(&p.gate)
        cooldown := 5*time.Second if explicit else time.Minute
        if p.catalog_request || (!explicit && len(p.catalog) > 0) ||
           (p.last_refresh != {} && time.tick_since(p.last_refresh) < cooldown) {
            sync.mutex_unlock(&p.gate)
            return
        }
        p.catalog_request = true
        sync.mutex_unlock(&p.gate)
        ready := provider.ready(h.directory)
        catalog: []provider.Model
        if ready do catalog, _ = provider.read_catalog(h.directory, p.allocator)
        sync.mutex_lock(&p.gate)
        defer sync.mutex_unlock(&p.gate)
        if ready do p.last_refresh = time.tick_now()
        if len(catalog) > 0 || !ready {
            provider.close_catalog(p.catalog, p.allocator)
            p.catalog = catalog
        }
        p.catalog_request = false
    }
}

// JSON uses the caller's allocator. Catalog fetches never hold the preferences mutex.
preferences_read :: proc(h: ^Host, refresh: bool) -> (string, string) {
    if refresh {
        refresh_catalog(h, true)
        refresh_agy_catalog(h)
    }
    p := &h.preferences
    sync.mutex_lock(&p.gate)
    defer sync.mutex_unlock(&p.gate)
    return preference_json(p)
}

preference_supported :: proc(choice: Model_Preference, models: []provider.Model) -> bool {
    for model in models {
        if model.id == choice.model {
            return (choice.effort == "" || slice.contains(model.efforts, choice.effort)) && (!choice.fast || model.fast)
        }
    }
    return false
}

preferences_save :: proc(h: ^Host, raw: string) -> (string, string) {
    proposed, valid := parse_preferences(raw)
    if !valid do return "", SETTINGS_INVALID
    p := &h.preferences
    sync.mutex_lock(&p.gate)
    defer sync.mutex_unlock(&p.gate)
    if proposed.revision != p.record.revision do return "", SETTINGS_CONFLICT
    models := available_models(p)
    for role_index in 0..<2 {
        memory := role_index == 1
        selected := role_preference(proposed, memory)
        catalog := available_agy_models(p) if !memory && strings.has_prefix(selected.model, AGY_PREFIX) else models
        if selected != role_preference(p.record, memory) && !preference_supported(selected, catalog) {
            return "", "The selected model, Effort, or Fast setting is unavailable."
        }
    }
    revision, _ := strconv.parse_u64(p.record.revision, 10)
    if revision == max(u64) do return "", "Could not update the model settings revision."
    proposed.revision = fmt.tprintf("%d", revision + 1)
    data, err := json.marshal(proposed, allocator=context.temp_allocator)
    path := preference_path(h)
    if err != nil || (os.exists(path) && !safe_file(path)) || !write_atomic(path, data, replace=true) {
        return "", "Could not save the model settings."
    }
    delete_preference_record(p.record, p.allocator)
    p.record = copy_preference_record(proposed, p.allocator)
    sync.sema_post(&h.memory_wake)
    return preference_json(p)
}

dispatch_preferences :: proc(c: ^Call, op, raw: string, refresh_models: bool) -> bool {
    if c.auth != .Mutual do return event(c, "error", "This operation requires mutual pairing.")
    data, err: string
    if op == "settings_set" {
        data, err = preferences_save(c.host, raw)
    } else {
        if !refresh_models do refresh_catalog(c.host, false)
        data, err = preferences_read(c.host, refresh_models)
    }
    if err == SETTINGS_CONFLICT {
        return send_json(c, struct {event, text, code: string, id: i64}{"error", err, "settings_conflict", 0})
    }
    if err != "" do return event(c, "error", err)
    defer delete(data)
    return ws.frame(c.socket, data)
}
