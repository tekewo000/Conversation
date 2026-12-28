package main

import db "../core"
import "gitbackup"
import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

UPLOAD_CHUNK :: 128*1024
MANIFEST_MAX :: 8*1024*1024
FILE_MAX :: 64*1024*1024 + 33

Manifest :: struct {
    format: int,
    person_id: string,
    cursor: i64,
    message_count: i32,
    files: []Transfer_File,
}

Manifest_Cache :: struct {
    person, digest: string,
    files: map[string]i64,
    arena: mem.Dynamic_Arena,
}

Transfer_File :: struct {
    path, sha256: string,
    size: i64,
}

Migration_Receipt :: struct {
    migration_id, sha256: string,
    cursor: i64,
    message_count: i32,
}

Profile_Metadata :: struct {
    display_name, repository: string,
    repository_id: i64,
    image_mode: bool,
}

Migration_Response :: struct {
    state, person_id, migration_id, file, display_name, repository, sha256: string,
    offset, cursor, repository_id: i64,
    message_count: i32,
    selected: bool,
    capabilities: []string,
}

PROFILE_CAPABILITIES := [?]string{"migration_v1", "profile_v1", "assets_v1", "backup_v1"}

person_dir :: proc(root, id: string) -> string { return fmt.tprintf("%s/people/%s", root, id) }
incoming_dir :: proc(root, id: string) -> string { return fmt.tprintf("%s/incoming/%s", root, id) }

sha256_hex :: proc(data: []byte) -> string {
    state: sha2.Context_256
    digest: [32]byte
    sha2.init_256(&state)
    sha2.update(&state, data)
    sha2.final(&state, digest[:])
    const_hex := "0123456789abcdef"
    encoded := make([]byte, 64, context.temp_allocator)
    for value, i in digest {
        encoded[i*2] = const_hex[value>>4]
        encoded[i*2+1] = const_hex[value&15]
    }
    return string(encoded)
}

lower_hex :: proc(value: string, count: int) -> bool {
    if len(value) != count do return false
    for c in value {
        if (c < '0' || c > '9') && (c < 'a' || c > 'f') do return false
    }
    return true
}

directory_exists :: proc(path: string) -> bool {
    info, err := os.lstat(path, context.temp_allocator)
    return err == nil && info.type == .Directory
}

read_secret_json :: proc(path: string, output: ^$T) -> bool {
    if !safe_file(path) do return false
    bytes := load_secret(path)
    defer delete(bytes)
    defer if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
    return len(bytes) > 0 && json.unmarshal(bytes, output, .JSON, context.temp_allocator) == nil
}

receipt :: proc(path: string) -> (value: Migration_Receipt, ok: bool) {
    ok = read_secret_json(path, &value) && db.person_uuid_valid(value.migration_id) && lower_hex(value.sha256, 64)
    return
}

profile_metadata :: proc(dir: string) -> (meta: Profile_Metadata, ok: bool) {
    ok = read_secret_json(fmt.tprintf("%s/meta.dpapi", dir), &meta)
    return
}

profile_status :: proc(h: ^Host, id: string) -> Migration_Response {
    result := Migration_Response{state="missing", person_id=id, capabilities=PROFILE_CAPABILITIES[:]}
    stage := incoming_dir(h.directory, id)
    destination := person_dir(h.directory, id)
    info, ok := receipt(fmt.tprintf("%s/migration.dpapi", destination))
    switch {
    case ok:
        result.state = "active"
        result.selected = h.person_id == id && h.storage_ready
        meta, _ := profile_metadata(destination)
        result.display_name, result.repository, result.repository_id = meta.display_name, meta.repository, meta.repository_id
    case os.exists(destination):
        result.state = "conflict"
    case:
        info, ok = receipt(fmt.tprintf("%s/person/migration.dpapi", stage))
        if ok {
            result.state = "prepared"
        } else {
            info, ok = receipt(fmt.tprintf("%s/upload.dpapi", stage))
            if ok do result.state = "uploading"
        }
    }
    result.migration_id, result.cursor, result.message_count = info.migration_id, info.cursor, info.message_count
    result.sha256 = info.sha256
    return result
}

valid_component :: proc(value: string) -> bool {
    if value == "" || len(value) > 150 || strings.has_suffix(value, ".") do return false
    for c in value {
        if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '.' && c != '-' && c != '_' do return false
    }
    stem, _, _ := strings.partition(value, ".")
    if stem == "con" || stem == "prn" || stem == "aux" || stem == "nul" do return false
    return len(stem) != 4 || (!(strings.has_prefix(stem, "com") || strings.has_prefix(stem, "lpt")) || stem[3] < '0' || stem[3] > '9')
}

media_name :: proc(path: string) -> (name: string, image, ok: bool) {
    if !strings.has_prefix(path, "media/") do return
    name = path[len("media/"):]
    stem, separator, ext := strings.partition(name, ".")
    if separator == "" || !lower_hex(stem, 64) do return
    image = ext == "jpg" || ext == "png" || ext == "webp" || ext == "gif"
    ok = image || ext == "mp4" || ext == "webm" || ext == "mov" || ext == "pdf" || ext == "txt"
    return
}

archive_cursor :: proc(path: string) -> (i64, bool) {
    if len(path) != 29 || !strings.has_prefix(path, "archive/") || !strings.has_suffix(path, ".json") do return 0, false
    value := path[8:24]
    for c in value {
        if c < '0' || c > '9' do return 0, false
    }
    return strconv.parse_i64(value, 10)
}

transfer_limit :: proc(path: string) -> i64 {
    switch path {
    case "manifest.json": return MANIFEST_MAX
    case "data-key.bin": return 32
    case "meta.json": return 4096
    case "person.md", "profile.md", "person.json", "display-name.json", "state.json", ".git-sync.json", ".git-rebind.json":
        return FILE_MAX
    case "icon.png":
        return 25*1024*1024 + 33
    }
    if _, ok := archive_cursor(path); ok do return db.ARCHIVE_DELTA_MAX
    if _, _, ok := media_name(path); ok do return 25*1024*1024 + 33
    if len(path) > 360 || !(strings.has_prefix(path, "export/") || strings.has_prefix(path, ".interrupted-writes/")) do return 0
    for part in strings.split(path, "/", context.temp_allocator) {
        if !valid_component(part) do return 0
    }
    return FILE_MAX
}

upload_path :: proc(stage, path: string) -> string {
    return fmt.tprintf("%s/files/%s", stage, sha256_hex(transmute([]byte)path))
}

// Each acknowledged piece has been written with write-through and renamed
// from the pending name. Retrying a piece compares bytes at its exact offset.
write_chunk :: proc(dir: string, offset, total: i64, data: []byte, limit: i64) -> bool {
    if len(data) == 0 || len(data) > UPLOAD_CHUNK || offset < 0 || offset % UPLOAD_CHUNK != 0 ||
       offset > limit-i64(len(data)) || total < 0 || total > limit ||
       (total != 0 && i64(len(data)) != min(total-offset, UPLOAD_CHUNK)) ||
       !safe_directory(dir) {
        return false
    }
    if offset > 0 {
        prior := fmt.tprintf("%s/%d", dir, offset-UPLOAD_CHUNK)
        if !safe_file(prior) do return false
        previous := load_secret(prior)
        defer if len(previous) > 0 do crypto.zero_explicit(raw_data(previous), len(previous))
        defer delete(previous)
        if len(previous) != UPLOAD_CHUNK do return false
    }
    return store_exact(fmt.tprintf("%s/%d", dir, offset), data, true)
}

// Decrypt one piece at a time. No plain archive or recovery key is written.
read_upload :: proc(dir: string, size, limit: i64, expected: string) -> (data: []byte, ok: bool) {
    if size < -1 || size > limit do return
    bytes := make([dynamic]byte, 0, min(int(limit), UPLOAD_CHUNK), context.allocator)
    defer if !ok {
        if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
        delete(bytes)
    }
    for offset := i64(0); offset < limit && (size < 0 || offset < size); offset += UPLOAD_CHUNK {
        chunk := fmt.tprintf("%s/%d", dir, offset)
        if size < 0 && !os.exists(chunk) do break
        if !safe_file(chunk) do return
        part := load_secret(chunk)
        defer delete(part)
        defer if len(part) > 0 do crypto.zero_explicit(raw_data(part), len(part))
        if len(part) == 0 || i64(len(part)) > min(limit-offset, UPLOAD_CHUNK) ||
           (size >= 0 && i64(len(part)) != min(size-offset, UPLOAD_CHUNK)) {
            return
        }
        append(&bytes, ..part)
        if len(part) < UPLOAD_CHUNK do break
    }
    if len(bytes) == 0 || (size >= 0 && i64(len(bytes)) != size) || sha256_hex(bytes[:]) != expected {
        return
    }
    return bytes[:], true
}

manifest_valid :: proc(manifest: ^Manifest, id: string) -> bool {
    if manifest.format != 1 || manifest.person_id != id || manifest.cursor < 1 || manifest.message_count < 0 do return false
    seen := make(map[string]bool, len(manifest.files), context.temp_allocator)
    for entry in manifest.files {
        limit := transfer_limit(entry.path)
        if entry.path == "manifest.json" || entry.size <= 0 || entry.size > limit ||
           (entry.path == "data-key.bin" && entry.size != 32) || seen[entry.path] ||
           !lower_hex(entry.sha256, 64) {
            return false
        }
        seen[entry.path] = true
    }
    return seen["data-key.bin"] && seen["meta.json"] && seen["person.md"] && seen["profile.md"] &&
           seen["person.json"] && seen["archive/0000000000000000.json"]
}

read_manifest :: proc(stage, id, digest: string) -> (manifest: Manifest, ok: bool) {
    data, read_ok := read_upload(upload_path(stage, "manifest.json"), -1, MANIFEST_MAX, digest)
    if !read_ok do return
    defer delete(data)
    ok = json.unmarshal(data, &manifest, .JSON, context.temp_allocator) == nil && manifest_valid(&manifest, id)
    return
}

clear_manifest_cache :: proc(cache: ^Manifest_Cache) {
    if cache.files != nil do mem.dynamic_arena_destroy(&cache.arena)
    cache^ = {}
}

declared_file :: proc(cache: ^Manifest_Cache, stage, id, digest, path: string, size: i64) -> bool {
    if cache.person != id || cache.digest != digest {
        manifest, verified := read_manifest(stage, id, digest)
        if !verified do return false
        clear_manifest_cache(cache)
        mem.dynamic_arena_init(&cache.arena)
        allocator := mem.dynamic_arena_allocator(&cache.arena)
        cache.person, cache.digest = strings.clone(id, allocator), strings.clone(digest, allocator)
        cache.files = make(map[string]i64, len(manifest.files), allocator)
        for file in manifest.files do cache.files[strings.clone(file.path, allocator)] = file.size
    }
    expected, exists := cache.files[path]
    return exists && size == expected
}

restore_asset :: proc(dir, id, path: string, encoded, key: []byte) -> bool {
    // Export snapshots may contain old formats. Retain their original bytes
    // under DPAPI irrespective of the export's own encryption version.
    if strings.has_prefix(path, "export/") {
        target := fmt.tprintf("%s/retained/%s", dir, path)
        return safe_directory(fmt.tprintf("%s/retained", dir)) &&
               ensure_parent(dir, fmt.tprintf("retained/%s", path)) && store_exact(target, encoded, true)
    }
    plain: []byte
    ok: bool
    name, image, media := media_name(path)
    if path == "icon.png" || image {
        plain, ok = gitbackup.image_open(key, id, name if image else path, encoded)
    } else {
        plain, ok = gitbackup.data_open(key, id, "file", path, encoded)
    }
    defer delete(plain)
    defer if len(plain) > 0 do crypto.zero_explicit(raw_data(plain), len(plain))
    if !ok || (media && sha256_hex(plain) != name[:64]) do return false
    if path == "person.md" {
        statement := db.prepare("SELECT source_sha256 FROM source_documents")
        if statement == nil do return false
        defer db.sqlite3_finalize(statement)
        if db.sqlite3_step(statement) != 100 ||
           sha256_hex(plain) != string(db.sqlite3_column_text(statement, 0)) {
            return false
        }
    }
    return ensure_parent(dir, path) && store_exact(fmt.tprintf("%s/%s", dir, path), encoded)
}

ensure_parent :: proc(dir, path: string) -> bool {
    nested := dir
    fields := strings.split(path, "/", context.temp_allocator)
    for component in fields[:len(fields)-1] {
        nested = fmt.tprintf("%s/%s", nested, component)
        if !safe_directory(nested) do return false
    }
    return true
}

Archive_Header :: struct {
    person: struct {id: string},
    from_cursor, through_cursor: i64,
    has_more: bool,
}

restore_archive :: proc(id, path: string, data: []byte, cursor, target: i64) -> (i64, bool) {
    start, _ := archive_cursor(path)
    header: Archive_Header
    if start != cursor || strings.contains_rune(string(data), 0) ||
       json.unmarshal(data, &header, .JSON, context.temp_allocator) != nil ||
       header.person.id != id || header.from_cursor != cursor || header.through_cursor <= cursor ||
       header.through_cursor > target || header.has_more != (header.through_cursor < target) {
        return cursor, false
    }
    return header.through_cursor, db.conversation_apply_archive(strings.clone_to_cstring(string(data), context.temp_allocator))
}

restore_migration :: proc(stage: string, manifest: ^Manifest, original: Migration_Receipt) -> bool {
    destination := fmt.tprintf("%s/person", stage)
    if !safe_directory(destination) || !open_storage(destination) do return false
    defer db.conversation_close()
    id := manifest.person_id
    cursor := i64(0)
    for entry in manifest.files {
        if _, archive := archive_cursor(entry.path); !archive do continue
        scratch: mem.Dynamic_Arena
        mem.dynamic_arena_init(&scratch)
        defer mem.dynamic_arena_destroy(&scratch)
        context.temp_allocator = mem.dynamic_arena_allocator(&scratch)
        bytes, ok := read_upload(upload_path(stage, entry.path), entry.size, db.ARCHIVE_DELTA_MAX, entry.sha256)
        defer delete(bytes)
        defer if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
        if !ok do return false
        cursor, ok = restore_archive(id, entry.path, bytes, cursor, manifest.cursor)
        if !ok do return false
    }
    if cursor != manifest.cursor || db.scalar("SELECT coalesce(max(id),0) FROM archive_transactions") != cursor ||
       db.conversation_message_count() != manifest.message_count {
        return false
    }
    key: []byte
    defer delete(key)
    defer if len(key) > 0 do crypto.zero_explicit(raw_data(key), len(key))
    for entry in manifest.files {
        if entry.path != "data-key.bin" do continue
        key, _ = read_upload(upload_path(stage, entry.path), entry.size, 32, entry.sha256)
    }
    if len(key) != 32 || !store_exact(fmt.tprintf("%s/recovery.dpapi", destination), key, true) do return false
    for entry in manifest.files {
        if entry.path == "data-key.bin" do continue
        if _, archive := archive_cursor(entry.path); archive do continue
        scratch: mem.Dynamic_Arena
        mem.dynamic_arena_init(&scratch)
        defer mem.dynamic_arena_destroy(&scratch)
        context.temp_allocator = mem.dynamic_arena_allocator(&scratch)
        bytes, ok := read_upload(upload_path(stage, entry.path), entry.size, transfer_limit(entry.path), entry.sha256)
        defer delete(bytes)
        if !ok do return false
        if entry.path == "meta.json" {
            meta: Profile_Metadata
            if json.unmarshal(bytes, &meta, .JSON, context.temp_allocator) != nil ||
               !db.person_text_valid(meta.display_name, 256) || meta.repository_id < 0 ||
               !store_exact(fmt.tprintf("%s/meta.dpapi", destination), bytes, true) {
                return false
            }
        } else if !restore_asset(destination, id, entry.path, bytes, key) {
            return false
        }
    }
    completed := original
    completed.cursor, completed.message_count = manifest.cursor, manifest.message_count
    data, err := json.marshal(completed, allocator=context.temp_allocator)
    return err == nil && store_exact(fmt.tprintf("%s/migration.dpapi", destination), data, true)
}

verify_prepared :: proc(directory, id: string, migrated: Migration_Response) -> bool {
    if !safe_file(fmt.tprintf("%s/recovery.dpapi", directory)) ||
       !safe_file(fmt.tprintf("%s/meta.dpapi", directory)) {
        return false
    }
    handle := open_encrypted(directory, false)
    if handle == nil do return false
    defer db.sqlite3_close(handle)
    summary: db.Statement
    sql: cstring = "SELECT person_id,(SELECT coalesce(max(id),0) FROM archive_transactions),(SELECT count(*) FROM messages) FROM person_profiles WHERE slot=1"
    if db.sqlite3_prepare_v2(handle, sql, -1, &summary, nil) != 0 do return false
    defer db.sqlite3_finalize(summary)
    if db.sqlite3_step(summary) != 100 || string(db.sqlite3_column_text(summary, 0)) != id ||
       db.sqlite3_column_int64(summary, 1) != migrated.cursor ||
       db.sqlite3_column_int64(summary, 2) != i64(migrated.message_count) {
        return false
    }
    check: db.Statement
    if db.sqlite3_prepare_v2(handle, "PRAGMA quick_check(1)", -1, &check, nil) != 0 do return false
    defer db.sqlite3_finalize(check)
    return db.sqlite3_step(check) == 100 && string(db.sqlite3_column_text(check, 0)) == "ok"
}

migration_request :: proc(h: ^Host, req: Request) -> (Migration_Response, string) {
    id := req.person_id
    result: Migration_Response
    if !db.person_uuid_valid(id) do return result, "Invalid person ID."
    result = profile_status(h, id)
    if req.op == "profile_status" do return result, ""
    if !db.person_uuid_valid(req.migration_id) do return result, "Invalid migration ID."
    stage := incoming_dir(h.directory, id)
    destination := person_dir(h.directory, id)
    if result.state == "conflict" || (result.state != "missing" && result.migration_id != req.migration_id) {
        return result, "A different migration or person already exists on this PC."
    }
    if req.op == "migration_begin" {
        if !lower_hex(req.sha256, 64) do return result, "Invalid manifest digest."
        if result.state == "missing" {
            if !safe_directory(fmt.tprintf("%s/incoming", h.directory)) || !safe_directory(stage) ||
               !safe_directory(fmt.tprintf("%s/files", stage)) {
                return result, "Cannot create the staging directory."
            }
        }
        receipt_path := fmt.tprintf("%s/upload.dpapi", stage)
        switch result.state {
        case "prepared": receipt_path = fmt.tprintf("%s/person/migration.dpapi", stage)
        case "active": receipt_path = fmt.tprintf("%s/migration.dpapi", destination)
        }
        if result.state != "missing" {
            info, valid := receipt(receipt_path)
            if !valid || info.sha256 != req.sha256 do return result, "The manifest differs from the saved migration."
        } else {
            data, err := json.marshal(Migration_Receipt{migration_id=req.migration_id,sha256=req.sha256}, allocator=context.temp_allocator)
            if err != nil || !store_exact(receipt_path, data, true) do return result, "Cannot save migration metadata."
        }
        return profile_status(h, id), ""
    }
    if result.state == "missing" {
        return result, "" if req.op == "migration_abort" else "Start this migration first."
    }
    switch req.op {
    case "migration_abort":
        if result.state == "active" || os.remove_all(stage) != nil do return result, "Cannot cancel this migration."
        if h.upload_manifest.person == id do clear_manifest_cache(&h.upload_manifest)
    case "migration_chunk":
        if result.state != "uploading" do return result, "This upload is already complete."
        limit := transfer_limit(req.file)
        if req.file != "manifest.json" && !declared_file(&h.upload_manifest, stage, id, result.sha256, req.file, req.size) {
            return result, "The file is missing from the verified migration manifest."
        }
        bytes, err := base64.decode(req.data, allocator=context.temp_allocator)
        defer if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
        if limit <= 0 || err != nil ||
           !write_chunk(upload_path(stage, req.file), req.offset, req.size, bytes, limit) {
            return result, "Invalid, conflicting, or unsavable migration chunk."
        }
        result.file, result.offset = req.file, req.offset+i64(len(bytes))
        return result, ""
    case "migration_prepare":
        if result.state != "uploading" do return result, ""
        if host_busy(h) do return result, "The PC is working. Retry migration after it finishes."
        info, valid := receipt(fmt.tprintf("%s/upload.dpapi", stage))
        manifest, verified := read_manifest(stage, id, info.sha256)
        if !valid || !verified do return result, "Cannot verify the migration manifest."
        ok := restore_migration(stage, &manifest, info)
        h.storage_ready = open_host_storage(h, h.person_id)
        if !h.storage_ready do return result, "Cannot reopen the selected conversation."
        if !ok do return result, "Cannot verify and import the migration. The source remains on Android."
    case "migration_commit":
        if result.state == "active" do return result, ""
        prepared_path := fmt.tprintf("%s/person", stage)
        if result.state != "prepared" || !safe_directory(fmt.tprintf("%s/people", h.directory)) ||
           !verify_prepared(prepared_path, id, result) || !move_storage(prepared_path, destination) {
            return result, "Cannot activate an unverified or conflicting migration."
        }
        // A crash after promotion is recoverable from the immutable receipt in
        // the destination. Cleanup has no effect on its state.
        os.remove_all(stage)
        if h.upload_manifest.person == id do clear_manifest_cache(&h.upload_manifest)
    case: return result, "Unknown migration request."
    }
    return profile_status(h, id), ""
}
