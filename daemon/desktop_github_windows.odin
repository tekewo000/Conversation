#+build windows
package main

import db "../core"
import "gitbackup"
import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:time"

GitHub_Person :: struct {
    id, display_name, repository: string,
    enabled, running: bool,
    status: string,
    cursor: i64,
}

GitHub_People :: struct {
    people: []GitHub_Person,
    selected: string,
    running: bool,
    error: string,
}

GITHUB_BUSY :: "PC が処理中です。少し待ってから再試行してください。"
GITHUB_UNKNOWN_PERSON :: "このPCに移行済みの人物を選択してください。"
GITHUB_NO_REPOSITORY :: "移行済みの非公開リポジトリが設定されていません。"
GITHUB_LOCAL_ERROR :: "人物の保存先、復元キー、またはローカルの保存情報を確認できませんでした。"
GITHUB_READ_ERROR :: "人物一覧を読み取れませんでした。"

existing_github_directory :: proc(path: string) -> bool {
    attrs := win.GetFileAttributesW(win.utf8_to_wstring(path))
    return attrs != win.INVALID_FILE_ATTRIBUTES &&
           attrs & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) == win.FILE_ATTRIBUTE_DIRECTORY
}

registered_github_person :: proc(root, id: string) -> (string, Profile_Metadata, Migration_Receipt, bool) {
    if !db.person_uuid_valid(id) || !existing_github_directory(fmt.tprintf("%s/people", root)) do return "", {}, {}, false
    directory := person_dir(root, id)
    if !existing_github_directory(directory) do return "", {}, {}, false
    migrated, registered := receipt(fmt.tprintf("%s/migration.dpapi", directory))
    if !registered do return "", {}, {}, false
    meta, readable := profile_metadata(directory)
    if !readable do meta = {}
    return directory, meta, migrated, true
}

github_repository :: proc(meta: Profile_Metadata) -> string {
    if meta.repository_id <= 0 || !gitbackup.valid_repository(meta.repository) do return ""
    return meta.repository
}

update_github_row :: proc(row: ^GitHub_Person, status: Backup_Response) {
    row.enabled, row.running, row.status, row.cursor = status.enabled, status.running, status.status, status.cursor
}

github_window_state :: proc(ui: ^Desktop_State) -> (running, stopping: bool) {
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    return ui.running, ui.stopping
}

lock_github_gate :: proc(h: ^Host) -> bool {
    began := time.tick_now()
    for {
        if sync.mutex_try_lock(&h.gate) do return true
        if time.tick_since(began) >= 80*time.Millisecond do return false
        time.sleep(5*time.Millisecond)
    }
}

github_snapshot :: proc(h: ^Host, running: bool) -> GitHub_People {
    result := GitHub_People{people=[]GitHub_Person{}, running=running}
    root := fmt.tprintf("%s/people", h.directory)
    if !existing_github_directory(root) {
        if os.exists(root) do result.error = GITHUB_READ_ERROR
        return result
    }
    directory, open_err := os.open(root)
    if open_err != nil {
        result.error = GITHUB_READ_ERROR
        return result
    }
    entries, read_err := os.read_directory(directory, -1, context.temp_allocator)
    os.close(directory)
    if read_err != nil {
        result.error = GITHUB_READ_ERROR
        return result
    }
    rows := make([dynamic]GitHub_Person, 0, len(entries), context.temp_allocator)
    for entry in entries {
        if entry.type != .Directory do continue
        _, meta, _, found := registered_github_person(h.directory, entry.name)
        if !found do continue
        display := meta.display_name if db.person_text_valid(meta.display_name, 256) else entry.name
        row := GitHub_Person{id=entry.name, display_name=display, repository=github_repository(meta)}
        append(&rows, row)
    }
    slice.sort_by(rows[:], proc(a, b: GitHub_Person) -> bool {
        return a.id < b.id if a.display_name == b.display_name else a.display_name < b.display_name
    })
    result.people = rows[:]
    if !lock_github_gate(h) {
        result.error = GITHUB_BUSY
    } else {
        result.selected = strings.clone(h.person_id, context.temp_allocator)
        for &row in rows {
            if status, known := h.backup_results[row.id]; known && row.repository != "" do update_github_row(&row, status)
        }
        sync.mutex_unlock(&h.gate)
    }
    for &row in rows {
        if row.status == "" do update_github_row(&row, local_backup_status(person_dir(h.directory, row.id), row.id, row.repository))
    }
    if result.selected == "" {
        path := fmt.tprintf("%s/%s", h.directory, SELECTED_FILE)
        if safe_file(path) {
            selected := load_secret(path)
            defer delete(selected)
            if db.person_uuid_valid(string(selected)) do result.selected = strings.clone(string(selected), context.temp_allocator)
        }
    }
    return result
}

gui_github_people :: proc(data: rawptr, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    running, _ := github_window_state(ui)
    snapshot := github_snapshot(ui.host, running)
    payload, err := json.marshal(snapshot, allocator=allocator)
    if err != nil do return strings.clone(`{"people":[],"selected":"","running":false,"error":"人物一覧を読み取れませんでした。"}`, allocator)
    return string(payload)
}

github_credential_error :: proc(status: gitbackup.Credential_Status) -> string {
    switch status {
    case .Valid: return ""
    case .Invalid_Token: return "GitHub のパーソナルアクセストークンを確認してください。"
    case .Local_Error: return GITHUB_LOCAL_ERROR
    case .Pending_Rebind: return "保存先の移行が保留中です。移行を完了してから再試行してください。"
    case .Access: return "GitHub がトークンを受け付けませんでした。対象リポジトリへのアクセスを確認してください。"
    case .Permissions: return "トークンの対象リポジトリと Contents の読み取り・書き込み権限を確認してください。"
    case .Conflict: return "GitHub の非公開リポジトリ、既定ブランチ、または既存の保存内容を確認できませんでした。"
    case .Remote_Error: return "GitHub の保存内容を読み取れませんでした。接続とトークンの権限を確認してください。"
    }
    return GITHUB_LOCAL_ERROR
}

configure_github_person :: proc(h: ^Host, person: string, token: []byte) -> string {
    if !gitbackup.valid_token(token) do return github_credential_error(.Invalid_Token)
    secret: [255]byte
    copy(secret[:], token)
    defer crypto.zero_explicit(&secret, size_of(secret))
    if !lock_github_gate(h) do return GITHUB_BUSY
    if h.stopping {
        sync.mutex_unlock(&h.gate)
        return GITHUB_BUSY
    }
    directory, meta, migrated, exists := registered_github_person(h.directory, person)
    if !exists || github_repository(meta) == "" {
        sync.mutex_unlock(&h.gate)
        return GITHUB_NO_REPOSITORY if exists else GITHUB_UNKNOWN_PERSON
    }
    if !safe_file(fmt.tprintf("%s/recovery.dpapi", directory)) {
        sync.mutex_unlock(&h.gate)
        return GITHUB_LOCAL_ERROR
    }
    previous := backup_status(h, directory, person)
    if previous.running {
        sync.mutex_unlock(&h.gate)
        return "保存またはトークンの確認が終わってから再試行してください。"
    }
    state := previous
    state.running, state.configuring, state.status = true, true, "validating"
    record_backup(h, state)
    sync.mutex_unlock(&h.gate)

    expected := gitbackup.Metadata{meta.display_name, meta.repository, meta.repository_id}
    verified := gitbackup.validate_credential(directory, person, expected, secret[:len(token)])

    sync.mutex_lock(&h.gate)
    defer sync.mutex_unlock(&h.gate)
    // Keep the previous status unless we commit the replacement successfully.
    defer record_backup(h, previous)
    if verified != .Valid do return github_credential_error(verified)
    if h.stopping do return GITHUB_BUSY
    _, latest, latest_receipt, registered := registered_github_person(h.directory, person)
    if !registered || latest_receipt != migrated || latest.repository != meta.repository || latest.repository_id != meta.repository_id {
        return GITHUB_LOCAL_ERROR
    }
    if !gitbackup.configure(directory, person, secret[:len(token)], expected) do return "トークンをWindowsに保存できませんでした。"
    previous.enabled, previous.status = true, "ready"
    return ""
}

gui_github_configure :: proc(data: rawptr, person: string, token: []byte, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    _, stopping := github_window_state(ui)
    if stopping do return strings.clone(GITHUB_BUSY, allocator)
    err := configure_github_person(ui.host, person, token)
    return strings.clone(err, allocator) if err != "" else ""
}

request_github_backup :: proc(h: ^Host, person: string) -> string {
    if !lock_github_gate(h) do return GITHUB_BUSY
    defer sync.mutex_unlock(&h.gate)
    if h.stopping do return GITHUB_BUSY
    directory, meta, _, registered := registered_github_person(h.directory, person)
    if !registered do return GITHUB_UNKNOWN_PERSON
    if github_repository(meta) == "" do return GITHUB_NO_REPOSITORY
    current := backup_status(h, directory, person)
    if !current.enabled do return "先にこの人物の GitHub トークンを保存してください。"
    if current.configuring do return "トークンの確認が終わってから再試行してください。"
    if current.running do return ""
    current.running, current.status = true, "waiting"
    record_backup(h, current)
    queue_backup(h)
    return ""
}

gui_github_backup :: proc(data: rawptr, person: string, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    running, stopping := github_window_state(ui)
    if stopping do return strings.clone(GITHUB_BUSY, allocator)
    if !running do return strings.clone("PCホストを起動してから保存を開始してください。", allocator)
    err := request_github_backup(ui.host, person)
    return strings.clone(err, allocator) if err != "" else ""
}

when #config(CONVERSATION_OFFLINE_TEST, false) {
    GITHUB_FIXTURE_FIRST :: "38aba190-9397-440a-89df-46d24c050002"
    GITHUB_FIXTURE_SECOND :: "38aba190-9397-440a-89df-46d24c050003"

    seed_github_fixture :: proc(root: string) -> string {
        if !existing_github_directory(root) do return "Fixture directory must already exist."
        directory, open_err := os.open(root)
        if open_err != nil do return "Could not open the fixture directory."
        entries, read_err := os.read_directory(directory, -1, context.temp_allocator)
        os.close(directory)
        if read_err != nil do return "Could not inspect the fixture directory."
        for entry in entries {
            if entry.name == "." || entry.name == ".." do continue
            if entry.name == "host.lock" && safe_file(fmt.tprintf("%s/host.lock", root)) do continue
            return "Fixture directory is not empty."
        }
        if !safe_directory(fmt.tprintf("%s/people", root)) do return "Could not make fixture people."
        fixtures := [?]struct {id, name, repo, migration: string, repository_id: i64}{
            {GITHUB_FIXTURE_FIRST, "同期テスト一郎", "owner/private", "97e2b4e7-0a90-4a90-89ef-8075a29c39ac", 49},
            {GITHUB_FIXTURE_SECOND, "同期テスト二郎", "owner/secondary", "97e2b4e7-0a90-4a90-89ef-8075a29c39ad", 50},
        }
        for person in fixtures {
            dir := person_dir(root, person.id)
            if !safe_directory(dir) || !seed_github_person(dir, person.id, person.migration, {person.name, person.repo, person.repository_id, false}) {
                return "Could not write the synthetic migrated person."
            }
        }
        path := fmt.tprintf("%s/%s", root, SELECTED_FILE)
        if !store_exact(path, transmute([]byte)string(GITHUB_FIXTURE_FIRST), true) do return "Could not select the synthetic person."
        return ""
    }

    seed_github_person :: proc(dir, person, migration: string, meta: Profile_Metadata) -> bool {
        if !open_storage(dir) do return false
        defer db.conversation_close()
        source := fmt.tprintf("# %s\nオフライン試験用の人物です。\n", meta.display_name)
        profile, profile_err := json.marshal(struct {
            person_id, name, profile, source_md, source_sha256: string,
            seeds: []json.Object,
        }{person, meta.display_name, "オフライン試験", source, sha256_hex(transmute([]byte)source), []json.Object{}}, allocator=context.temp_allocator)
        if profile_err != nil || !db.conversation_import_person(strings.clone_to_cstring(string(profile), context.temp_allocator)) do return false
        cursor := db.scalar("SELECT coalesce(max(id),0) FROM archive_transactions")
        migrated := Migration_Receipt{migration, sha256_hex(transmute([]byte)source), cursor, db.conversation_message_count()}
        receipt_data, receipt_err := json.marshal(migrated, allocator=context.temp_allocator)
        meta_data, meta_err := json.marshal(meta, allocator=context.temp_allocator)
        if receipt_err != nil || meta_err != nil do return false
        key: [32]byte
        crypto.rand_bytes(key[:])
        defer crypto.zero_explicit(&key, size_of(key))
        sealed, sealed_ok := gitbackup.data_seal(key[:], person, "file", "person.md", transmute([]byte)source)
        defer delete(sealed)
        return sealed_ok && store_exact(fmt.tprintf("%s/person.md", dir), sealed, false) &&
               store_exact(fmt.tprintf("%s/recovery.dpapi", dir), key[:], true) &&
               store_exact(fmt.tprintf("%s/meta.dpapi", dir), meta_data, true) &&
               store_exact(fmt.tprintf("%s/migration.dpapi", dir), receipt_data, true)
    }
}
