package desktop

import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import win "core:sys/windows"
import "core:thread"

GITHUB_CREATE_TOKEN_URL :: "https://github.com/settings/personal-access-tokens/new?name=Conversation-PC&contents=write"
GITHUB_TOKEN_LIMIT :: 255
GITHUB_FAILURE :: "トークンの確認に失敗しました。対象リポジトリと権限を確認してください。"

GitHub_Person :: struct {
    id, display_name, repository, status: string,
    enabled, running: bool,
    cursor: i64,
}

GitHub_People :: struct {
    people: []GitHub_Person,
    selected: string,
    running: bool,
    error: string,
}

GitHub_Operation :: enum {None, List, Configure, Backup}

GitHub_Job :: struct {
    api: API,
    operation: GitHub_Operation,
    person, output: string,
    memory: mem.Dynamic_Arena,
    token: [GITHUB_TOKEN_LIMIT]byte,
    token_length: int,
    configure_error, announces: bool,
}

GitHub_Dialog :: struct {
    registered, clearing_token, token_filled, list_error: bool,
    window, person_label, person, repo, status, token_label, token, guide, feedback: win.HWND,
    refresh, create_token, configure, backup, close: win.HWND,
    dpi: i32,
    font, heading_font: win.HFONT,
    tone: Tone,
    people_memory: mem.Dynamic_Arena,
    people: GitHub_People,
    job: GitHub_Job,
    worker: ^thread.Thread,
    selected_index, followups: int,
}

github_blocks_restart :: proc(ui: ^Desktop) -> bool {
    dialog := &ui.github
    return dialog.window != nil && (dialog.token_filled || dialog.worker != nil || github_selected(dialog).running)
}

github_selected :: proc(dialog: ^GitHub_Dialog) -> GitHub_Person {
    index := dialog.selected_index
    if index < 0 || index >= len(dialog.people.people) do return {}
    return dialog.people.people[index]
}

run_github_job :: proc(job: ^GitHub_Job) {
    api := job.api
    allocator := mem.dynamic_arena_allocator(&job.memory)
    switch job.operation {
    case .None:
    case .List:
        job.output = api.github_people(api.user_data, allocator)
    case .Configure:
        run_github_configure(job)
    case .Backup:
        job.output = api.github_backup(api.user_data, job.person, allocator)
    }
}

run_github_configure :: proc(job: ^GitHub_Job) {
    // Keep even a malformed response in wipeable memory until it has been checked.
    response: [4096]byte
    defer _ = crypto.zero_explicit(raw_data(response[:]), len(response))
    defer _ = crypto.zero_explicit(raw_data(job.token[:]), len(job.token))
    arena: mem.Arena
    mem.arena_init(&arena, response[:])
    token := job.token[:job.token_length]
    result := job.api.github_configure(job.api.user_data, job.person, token, mem.arena_allocator(&arena))
    job.configure_error = result != ""
    if result != "" && len(result) <= 300 && !strings.contains(result, transmute(string)token) {
        job.output = strings.clone(result, mem.dynamic_arena_allocator(&job.memory))
    }
}

begin_github_job :: proc(ui: ^Desktop, operation: GitHub_Operation, person := "", announce := false) {
    dialog := &ui.github
    if dialog.worker != nil || ui.exiting do return
    dialog.job.operation = operation
    dialog.job.announces = announce
    dialog.job.api = ui.api
    dialog.job.person = strings.clone(person, mem.dynamic_arena_allocator(&dialog.job.memory))
    dialog.worker = thread.create_and_start_with_poly_data(&dialog.job, run_github_job, name = "Conversation GitHub backup settings")
    if dialog.worker == nil {
        reset_github_job(dialog)
        github_feedback(dialog, "処理を開始できませんでした。", .Error)
        return
    }
    win.SetTimer(dialog.window, GITHUB_JOB_TIMER, 100, nil)
    switch operation {
    case .None:
    case .List:
        if announce do github_feedback(dialog, "移行済みの人物を読み込んでいます…")
    case .Configure: github_feedback(dialog, "GitHub でトークンと権限を確認しています…")
    case .Backup: github_feedback(dialog, "バックアップを開始しています…")
    }
    refresh_github_controls(ui)
}

reset_github_job :: proc(dialog: ^GitHub_Dialog) {
    if dialog.worker != nil {
        thread.destroy(dialog.worker)
        dialog.worker = nil
    }
    if dialog.job.operation == .Configure && dialog.job.output != "" {
        _ = crypto.zero_explicit(raw_data(dialog.job.output), len(dialog.job.output))
    }
    _ = crypto.zero_explicit(raw_data(dialog.job.token[:]), len(dialog.job.token))
    dialog.job.token_length = 0
    dialog.job.configure_error = false
    dialog.job.announces = false
    dialog.job.operation = .None
    dialog.job.person = ""
    dialog.job.output = ""
    mem.dynamic_arena_free_all(&dialog.job.memory)
}

finish_github_job :: proc(ui: ^Desktop) {
    dialog := &ui.github
    if dialog.worker == nil || !thread.is_done(dialog.worker) do return
    win.KillTimer(dialog.window, GITHUB_JOB_TIMER)
    operation := dialog.job.operation
    switch operation {
    case .None:
    case .List:
        problem := list_github_people(dialog, dialog.job.output)
        if problem != "" {
            dialog.followups = max(dialog.followups, 2)
            if dialog.job.announces {
                github_feedback(dialog, problem, .Error)
                dialog.list_error = true
            }
        } else if dialog.job.announces || dialog.list_error {
            github_feedback(dialog, "")
        }
    case .Configure:
        if dialog.job.configure_error {
            github_feedback(dialog, dialog.job.output if dialog.job.output != "" else GITHUB_FAILURE, .Error)
        } else {
            github_feedback(dialog, "トークンを確認して保存しました。", .Success)
        }
    case .Backup:
        if dialog.job.output != "" {
            github_feedback(dialog, dialog.job.output, .Error)
        } else {
            github_feedback(dialog, "バックアップを開始しました。", .Success)
        }
    }
    reset_github_job(dialog)
    if operation == .Configure || operation == .Backup {
        dialog.followups = 3
        begin_github_job(ui, .List)
    }
    refresh_github_controls(ui)
}

list_github_people :: proc(dialog: ^GitHub_Dialog, raw: string) -> string {
    if dialog.token_filled do return ""
    next: GitHub_People
    if raw == "" || json.unmarshal_string(raw, &next, .JSON, context.temp_allocator) != nil {
        return "移行済みの人物を読み込めませんでした。"
    }
    if next.error != "" {
        return next.error
    }
    selected_id := github_selected(dialog).id
    if selected_id == "" do selected_id = next.selected
    chosen := 0 if len(next.people) > 0 else -1
    if !same_github_people(dialog.people.people, next.people) || dialog.selected_index < 0 {
        combo_reset(dialog.person)
        for person, index in next.people {
            name := person.display_name if person.display_name != "" else "名前未設定"
            label := fmt.tprintf("%s   /   %s", name, person.repository) if person.repository != "" else name
            combo_add(dialog.person, label)
            if person.id == selected_id do chosen = index
        }
        dialog.selected_index = chosen
        combo_select(dialog.person, chosen)
    }
    mem.dynamic_arena_free_all(&dialog.people_memory)
    dialog.people = {}
    _ = json.unmarshal_string(raw, &dialog.people, .JSON, mem.dynamic_arena_allocator(&dialog.people_memory))
    return ""
}

same_github_people :: proc(before, after: []GitHub_Person) -> bool {
    if len(before) != len(after) do return false
    for person, index in after {
        prior := before[index]
        if prior.id != person.id || prior.display_name != person.display_name || prior.repository != person.repository do return false
    }
    return true
}

read_github_token :: proc(dialog: ^GitHub_Dialog) -> bool {
    utf16: [GITHUB_TOKEN_LIMIT + 1]u16
    defer _ = crypto.zero_explicit(raw_data(utf16[:]), size_of(utf16))
    length := int(win.GetWindowTextW(dialog.token, raw_data(utf16[:]), len(utf16)))
    valid := length >= 16 && length <= len(dialog.job.token)
    for unit, index in utf16[:length] {
        if !(('A' <= unit && unit <= 'Z') || ('a' <= unit && unit <= 'z') || ('0' <= unit && unit <= '9') || unit == '_') {
            valid = false
            break
        }
        dialog.job.token[index] = byte(unit)
    }
    if !valid {
        _ = crypto.zero_explicit(raw_data(dialog.job.token[:]), len(dialog.job.token))
        return false
    }
    dialog.job.token_length = length
    return true
}

clear_github_token :: proc(dialog: ^GitHub_Dialog) {
    if dialog.token == nil || dialog.clearing_token do return
    dialog.clearing_token = true
    defer dialog.clearing_token = false

    // Replace the edit contents without recording undo, then clear the control.
    length := min(int(win.GetWindowTextLengthW(dialog.token)), GITHUB_TOKEN_LIMIT)
    if length > 0 {
        replacement: [GITHUB_TOKEN_LIMIT + 1]u16
        for i in 0..<length do replacement[i] = ' '
        win.SendMessageW(dialog.token, win.EM_SETSEL, 0, -1)
        win.SendMessageW(dialog.token, win.EM_REPLACESEL, 0, win.LPARAM(uintptr(raw_data(replacement[:]))))
        set_text(dialog.token, "")
    }
    win.SendMessageW(dialog.token, win.EM_EMPTYUNDOBUFFER, 0, 0)
    dialog.token_filled = false
}

github_status :: proc(value: string) -> string {
    switch value {
    case "disabled":          return "バックアップ無効"
    case "not_configured":    return "トークン未登録"
    case "ready":             return "バックアップ可能"
    case "validating":        return "トークンを確認中"
    case "pending_rebind":    return "再連携が必要"
    case "local_error":       return "ローカルデータの読み込みエラー"
    case "conflict":          return "GitHub で競合が発生"
    case "remote_error":      return "GitHub との通信に失敗"
    case "waiting":           return "バックアップ待ち"
    case "backing_up", "more": return "バックアップ中"
    case "synced":            return "同期済み"
    case "recovered":         return "同期を回復"
    case "unchanged":         return "変更なし"
    case "offline":           return "オフラインでバックアップ未完了"
    }
    return "状態を取得できません"
}
