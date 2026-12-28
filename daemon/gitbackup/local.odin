#+build windows
package gitbackup

import "../provider"
import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import win "core:sys/windows"

Status :: enum {
    Disabled, Not_Configured, Pending_Rebind, Local_Error, Conflict, Remote_Error,
    More, Synced, Recovered, Unchanged,
}

Read_Delta :: proc(cursor: i64, data: rawptr) -> string

Metadata :: struct {
    display_name: string,
    repository: string,
    repository_id: i64,
}

State :: struct {
    head: string,
    cursor: i64,
    repository_id: i64,
    repo, branch: string,
}

TOKEN_FILE :: "github-token.dpapi"
SYNC_FILE :: ".git-sync.json"

enabled :: proc(directory: string) -> bool {
    path := fmt.aprintf("%s/%s", directory, TOKEN_FILE)
    defer delete(path)
    attrs := win.GetFileAttributesW(win.utf8_to_wstring(path))
    return attrs != win.INVALID_FILE_ATTRIBUTES && attrs & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) == 0
}

// The host serializes changes to the person's token with any running backup.
configure :: proc(directory, person: string, token: []byte, expected: Metadata = {}) -> bool {
    if !valid_person(person) || !valid_token(token) || !os.is_directory(directory) do return false
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    meta, ok := read_meta(directory)
    if !ok || meta.repository == "" || (expected.repository_id != 0 &&
       (meta.repository != expected.repository || meta.repository_id != expected.repository_id)) {
        return false
    }
    key, key_ok := read_secret(directory, "recovery.dpapi")
    defer wipe(key)
    if !key_ok || len(key) != 32 do return false
    attrs := win.GetFileAttributesW(win.utf8_to_wstring(fmt.aprintf("%s/%s", directory, TOKEN_FILE)))
    if attrs != win.INVALID_FILE_ATTRIBUTES && attrs & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
        return false
    }
    protected, protect_ok := provider.protect_data(token)
    if !protect_ok do return false
    return replace_file(directory, TOKEN_FILE, protected)
}

run :: proc(directory, person: string, read_delta: Read_Delta, data: rawptr) -> (Status, i64) {
    return run_with_transport(directory, person, read_delta, data, {})
}

run_with_transport :: proc(directory, person: string, read_delta: Read_Delta, data: rawptr, mock: Transport) -> (Status, i64) {
    if !valid_person(person) || read_delta == nil do return .Local_Error, 0
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    meta, ok := read_meta(directory)
    if !ok do return .Local_Error, 0
    if meta.repository == "" do return .Disabled, 0
    key, key_ok := read_secret(directory, "recovery.dpapi")
    defer wipe(key)
    if !key_ok || len(key) != 32 do return .Local_Error, 0
    prior, prior_ok := read_state(directory, person, key, meta)
    if !prior_ok do return .Local_Error, 0
    if os.exists(fmt.aprintf("%s/.git-rebind.json", directory)) do return .Pending_Rebind, prior.cursor
    if !enabled(directory) do return .Not_Configured, prior.cursor
    token, token_ok := read_secret(directory, TOKEN_FILE)
    defer wipe(token)
    if !token_ok || !valid_token(token) do return .Local_Error, prior.cursor
    source, src_ok := read_person_file(directory, person, "person.md", key, 2 * 1024 * 1024)
    defer wipe(source)
    if !src_ok do return .Local_Error, prior.cursor
    icon, icon_ok := person_icon(directory, person, key)
    if !icon_ok do return .Local_Error, prior.cursor
    display, display_ok := display_name(directory, person, key)
    if !display_ok do return .Local_Error, prior.cursor
    delta := read_delta(prior.cursor, data)
    batch, batch_ok := build_batch(directory, person, meta.repository_id, key, source, icon, display, delta, prior.cursor)
    if !batch_ok do return .Local_Error, prior.cursor
    transport := Transport{https_request, &token}
    if mock.request != nil do transport = mock
    state, status := sync(transport, key, person, meta, prior, &batch)
    if status != .Synced && status != .Recovered && status != .Unchanged do return status, prior.cursor
    if state.head != prior.head {
        plain, err := json.marshal(state)
        if err != nil do return .Local_Error, prior.cursor
        encoded, sealed := data_seal(key, person, "file", SYNC_FILE, plain)
        if !sealed || !replace_file(directory, SYNC_FILE, encoded) do return .Local_Error, prior.cursor
    }
    if batch.has_more || state.cursor < batch.through do return .More, state.cursor
    return status, state.cursor
}

read_meta :: proc(directory: string) -> (Metadata, bool) {
    raw, ok := read_secret(directory, "meta.dpapi")
    defer wipe(raw)
    if !ok do return {}, false
    meta: Metadata
    if json.unmarshal(raw, &meta, .JSON) != nil do return {}, false
    if meta.repository == "" do return meta, meta.repository_id == 0
    return meta, valid_repository(meta.repository) && meta.repository_id > 0
}

read_state :: proc(directory, person: string, key: []byte, meta: Metadata) -> (State, bool) {
    path := fmt.aprintf("%s/%s", directory, SYNC_FILE)
    if !os.exists(path) do return {}, true
    raw, ok := read_person_file(directory, person, SYNC_FILE, key, 16384)
    defer wipe(raw)
    if !ok do return {}, false
    object: json.Object
    if json.unmarshal(raw, &object, .JSON) != nil do return {}, false
    if len(object) == 0 do return {}, true
    head := string_value(object, "head")
    repo := string_value(object, "repo")
    branch := string_value(object, "branch")
    cursor, cursor_ok := integer_value(object, "cursor")
    id, id_ok := integer_value(object, "repository_id")
    if !valid_oid(head) || !valid_branch(branch) || !cursor_ok || cursor < 0 || !id_ok || id != meta.repository_id || repo != meta.repository do return {}, false
    return {head, cursor, id, repo, branch}, true
}

display_name :: proc(directory, person: string, key: []byte) -> (string, bool) {
    filename :: "display-name.json"
    if !os.exists(fmt.aprintf("%s/%s", directory, filename)) do return "", true
    plain, ok := read_person_file(directory, person, filename, key, 4096)
    defer wipe(plain)
    object: json.Object
    if !ok || json.unmarshal(plain, &object, .JSON) != nil do return "", false
    version, _ := integer_value(object, "format")
    name := string_value(object, "name")
    return name, version == 1 && len(name) > 0 && len(name) <= 256
}

person_icon :: proc(directory, person: string, key: []byte) -> ([]byte, bool) {
    path := fmt.aprintf("%s/icon.png", directory)
    if !os.exists(path) do return nil, true
    encoded, ok := read_bounded(path, 1024 * 1024 + VAULT_OVERHEAD)
    if !ok do return nil, false
    plain, authenticated := image_open(key, person, "icon.png", encoded)
    defer wipe(plain)
    return encoded, authenticated
}

read_person_file :: proc(directory, person, name: string, key: []byte, limit: int) -> ([]byte, bool) {
    encoded, ok := read_bounded(fmt.aprintf("%s/%s", directory, name), limit + VAULT_OVERHEAD)
    if !ok do return nil, false
    return data_open(key, person, "file", name, encoded)
}

read_secret :: proc(directory, name: string) -> ([]byte, bool) {
    encoded, ok := read_bounded(fmt.aprintf("%s/%s", directory, name), 32 * 1024)
    if !ok do return nil, false
    return provider.unprotect_data(encoded)
}

read_bounded :: proc(path: string, limit: int) -> ([]byte, bool) {
    file, err := os.open(path)
    if err != nil do return nil, false
    defer os.close(file)
    info, stat_err := os.fstat(file, context.allocator)
    if stat_err != nil do return nil, false
    defer os.file_info_delete(info, context.allocator)
    if info.type != .Regular || info.size <= 0 || info.size > i64(limit) do return nil, false
    content := make([]byte, int(info.size))
    n, read_err := os.read_full(file, content)
    if read_err != nil || n != len(content) do return nil, false
    return content, true
}

replace_file :: proc(directory, name: string, data: []byte) -> bool {
    nonce: [16]byte
    crypto.rand_bytes(nonce[:])
    temp := fmt.aprintf("%s/github-%s.tmp", directory, hex_lower(nonce[:]))
    file, err := os.open(temp, {.Write, .Create, .Excl, .Sync})
    if err != nil do return false
    defer os.remove(temp)
    wrote, write_err := os.write(file, data)
    sync_err := os.sync(file)
    close_err := os.close(file)
    if wrote != len(data) || write_err != nil || sync_err != nil || close_err != nil do return false
    return os.rename(temp, fmt.aprintf("%s/%s", directory, name)) == nil
}

wipe :: proc(data: []byte) {
    if len(data) > 0 do crypto.zero_explicit(raw_data(data), len(data))
}

valid_token :: proc(token: []byte) -> bool {
    if len(token) < 16 || len(token) > 255 do return false
    for c in token {
        if !(ascii_alnum(c) || c == '_') do return false
    }
    return true
}

ascii_alnum :: proc(c: byte) -> bool {
    return ('A' <= c && c <= 'Z') || ('a' <= c && c <= 'z') || ('0' <= c && c <= '9')
}

ascii_hex :: proc(c: byte) -> bool {
    return ('0' <= c && c <= '9') || ('a' <= c && c <= 'f')
}

valid_person :: proc(person: string) -> bool {
    if len(person) != 36 do return false
    for i in 0..<len(person) {
        c := person[i]
        if i == 8 || i == 13 || i == 18 || i == 23 {
            if c != '-' do return false
        } else if !ascii_hex(c) do return false
    }
    return true
}

valid_oid :: proc(id: string) -> bool {
    if len(id) < 40 || len(id) > 64 do return false
    for i in 0..<len(id) { if !ascii_hex(id[i]) do return false }
    return true
}

valid_repository :: proc(repo: string) -> bool {
    split := strings.index_byte(repo, '/')
    if split < 1 || split > 39 || len(repo) - split - 1 < 1 || len(repo) - split - 1 > 100 do return false
    if !ascii_alnum(repo[0]) || !ascii_alnum(repo[split - 1]) || repo[split + 1:] == "." || repo[split + 1:] == ".." do return false
    for i in 0..<len(repo) {
        c := repo[i]
        if c >= 'A' && c <= 'Z' do return false
        if i == split || c == '-' || ascii_alnum(c) do continue
        if i < split || (c != '_' && c != '.') do return false
    }
    return true
}

valid_branch :: proc(branch: string) -> bool {
    return len(branch) > 0 && len(branch) <= 255 && !strings.contains_rune(branch, 0)
}
