package desktop

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import win "core:sys/windows"
import "core:thread"

API :: struct {
    user_data: rawptr,
    tray_only: bool,
    // Snapshot is inexpensive and may run concurrently with the worker.
    snapshot: proc(user_data: rawptr, allocator: mem.Allocator) -> string,
    start_host: proc(user_data: rawptr, ipv4: string, allocator: mem.Allocator) -> string,
    login: proc(user_data: rawptr, allocator: mem.Allocator) -> string,
    device_token: proc(user_data: rawptr, allocator: mem.Allocator) -> string,
    preferences: proc(user_data: rawptr, refresh: bool, allocator: mem.Allocator) -> string,
    save_preferences: proc(user_data: rawptr, body: string, allocator: mem.Allocator) -> string,
    github_people: proc(user_data: rawptr, allocator: mem.Allocator) -> string,
    // The token is borrowed for this call and wiped by the desktop immediately afterward.
    github_configure: proc(user_data: rawptr, person: string, token: []byte, allocator: mem.Allocator) -> string,
    github_backup: proc(user_data: rawptr, person: string, allocator: mem.Allocator) -> string,
    // Queues an update check or the action offered by the current update state.
    update: proc(user_data: rawptr, apply: bool),
    // Called before joining the worker so an interactive login can be cancelled.
    shutdown: proc(user_data: rawptr),
}

Host_Status :: struct {
    running, configured, authenticated: bool,
    ipv4, status: string,
    port: int,
    addresses: []string,
    settings_revision: string,
    version, update_state, update_version, update_message: string,
    installed, update_exit: bool,
}

Selection :: struct {
    revision: string,
    reply_model, reply_effort: string,
    reply_fast: bool,
    memory_model, memory_effort: string,
    memory_fast: bool,
}

Model :: struct {
    id, label: string,
    efforts: []string,
    fast: bool,
}

Preferences :: struct {
    revision: string,
    reply_model, reply_effort: string,
    reply_fast: bool,
    memory_model, memory_effort: string,
    memory_fast: bool,
    models: []Model,
    antigravity_models, reply_models: []Model,
    antigravity_status: string,
    usage, error: string,
}

Operation :: enum {
    None,
    Start,
    Login,
    Load,
    Refresh,
    Save,
    Copy_Token,
}

Job :: struct {
    api: API,
    operation: Operation,
    input, output, revision: string,
    memory: mem.Dynamic_Arena,
}

USAGE_URL :: "https://chatgpt.com/settings/usage"

run_job :: proc(job: ^Job) {
    allocator := mem.dynamic_arena_allocator(&job.memory)
    api := job.api
    switch job.operation {
    case .None:
    case .Start:
        if api.start_host != nil do job.output = api.start_host(api.user_data, job.input, allocator)
    case .Login:
        if api.login != nil do job.output = api.login(api.user_data, allocator)
    case .Load, .Refresh:
        if api.preferences != nil do job.output = api.preferences(api.user_data, job.operation == .Refresh, allocator)
    case .Save:
        if api.save_preferences != nil do job.output = api.save_preferences(api.user_data, job.input, allocator)
    case .Copy_Token:
        if api.device_token != nil do job.output = api.device_token(api.user_data, allocator)
    }
}

begin_job :: proc(ui: ^Desktop, operation: Operation, input := "") {
    if ui.worker != nil || ui.host.update_state == "applying" do return
    ui.job.api = ui.api
    ui.job.operation = operation
    allocator := mem.dynamic_arena_allocator(&ui.job.memory)
    ui.job.input = strings.clone(input, allocator)
    ui.job.revision = strings.clone(ui.host.settings_revision, allocator)
    ui.worker = thread.create_and_start_with_poly_data(&ui.job, run_job, name = "Conversation desktop operation")
    if ui.worker == nil {
        reset_job(ui)
        feedback(ui, "操作を開始できませんでした。", .Error)
        return
    }
    win.SetTimer(ui.window, JOB_TIMER, 100, nil)
    switch operation {
    case .None:
    case .Start: feedback(ui, "PC ホストを起動しています…")
    case .Login: feedback(ui, "ブラウザーで ChatGPT にログインしてください。")
    case .Load: feedback(ui, "モデル設定を読み込んでいます…")
    case .Refresh: feedback(ui, "モデル一覧を更新しています…")
    case .Save: feedback(ui, "設定を保存しています…")
    case .Copy_Token: feedback(ui, "端末トークンを取得しています…")
    }
    update_enabled(ui)
}

reset_job :: proc(ui: ^Desktop) {
    if ui.worker != nil {
        thread.destroy(ui.worker)
        ui.worker = nil
    }
    mem.dynamic_arena_free_all(&ui.job.memory)
    ui.job.operation = .None
    ui.job.input = ""
    ui.job.output = ""
    ui.job.revision = ""
}

finish_job :: proc(ui: ^Desktop) {
    if ui.worker == nil || !thread.is_done(ui.worker) do return
    win.KillTimer(ui.window, JOB_TIMER)
    operation := ui.job.operation
    output := ui.job.output
    switch operation {
    case .None:
    case .Start, .Login:
        if output != "" {
            feedback(ui, output, .Error)
        } else if operation == .Start {
            feedback(ui, "PC ホストを起動しました。", .Success)
        } else {
            ui.attempted_preferences = false
            feedback(ui, "ChatGPT にログインしました。", .Success)
        }
    case .Load, .Refresh, .Save:
        check: Preferences
        valid := json.unmarshal_string(output, &check, .JSON, context.temp_allocator) == nil
        if valid && check.error != "" {
            message := check.error
            if message == "Settings changed. Reload and try again." {
                message = "別の端末で設定が変更されました。「再読み込み」を押してください。"
            }
            feedback(ui, message, .Error)
        } else if !valid || !load_preferences(ui, output) {
            feedback(ui, "モデル設定を読み込めませんでした。", .Error)
        } else if operation == .Save {
            feedback(ui, "保存しました。次のリクエストから適用されます。", .Success)
        } else if operation == .Refresh && ui.preferences.antigravity_status != "" {
            feedback(ui, ui.preferences.antigravity_status)
        } else if len(ui.preferences.models) == 0 {
            feedback(ui, "モデル一覧を取得できませんでした。「再読み込み」を押してください。", .Error)
        } else if ui.preferences.revision == "" {
            feedback(ui, "モデル設定を保存すると PC ホストを起動できます。")
        } else {
            feedback(ui, "モデル設定を読み込みました。", .Success)
        }
        if operation != .Save {
            ui.attempted_preferences = true
            delete(ui.attempted_revision)
            ui.attempted_revision = strings.clone(ui.job.revision, context.allocator)
        }
    case .Copy_Token:
        if output != "" && copy_to_clipboard(ui.window, output) {
            feedback(ui, "端末トークンをコピーしました。", .Success)
        } else {
            feedback(ui, "端末トークンをコピーできませんでした。", .Error)
        }
    }
    reset_job(ui)
    refresh_host(ui)
    if !ui.exiting do update_enabled(ui)
}

refresh_host :: proc(ui: ^Desktop) {
    if ui.api.snapshot == nil do return
    raw := ui.api.snapshot(ui.api.user_data, context.temp_allocator)
    if raw != "" && raw != ui.host_json {
        next: Host_Status
        if json.unmarshal_string(raw, &next, .JSON, context.temp_allocator) == nil {
            if next.update_exit {
                exit_window(ui)
                return
            }
            old_revision := strings.clone(ui.host.settings_revision, context.temp_allocator)
            if next.ipv4 != ui.host.ipv4 || !same_addresses(next.addresses, ui.host.addresses) {
                update_addresses(ui, next)
            }
            mem.dynamic_arena_free_all(&ui.host_memory)
            allocator := mem.dynamic_arena_allocator(&ui.host_memory)
            ui.host_json = strings.clone(raw, allocator)
            ui.host = {}
            _ = json.unmarshal_string(ui.host_json, &ui.host, .JSON, allocator)
            if next.settings_revision != old_revision {
                if ui.dirty && ui.worker == nil && ui.preferences.revision != next.settings_revision {
                    feedback(ui, "別の端末で設定が変更されました。編集内容を確認してください。", .Error)
                }
            }
            update_host_labels(ui)
            update_enabled(ui)
        }
    }
    notify_update_status(ui)
    if ui.worker != nil || ui.host_json == "" || ui.host.update_state == "applying" do return
    if !ui.attempted_start {
        ui.attempted_start = true
        if ui.host.configured && !ui.host.running && ui.host.ipv4 != "" && ui.api.start_host != nil {
            begin_job(ui, .Start, ui.host.ipv4)
            return
        }
    }
    if !ui.host.authenticated || ui.dirty || ui.api.preferences == nil do return
    if !ui.attempted_preferences ||
       (ui.host.settings_revision != ui.preferences.revision && ui.host.settings_revision != ui.attempted_revision) {
        ui.attempted_preferences = true
        begin_job(ui, .Load)
    }
}

same_addresses :: proc(a, b: []string) -> bool {
    if len(a) != len(b) do return false
    for value, i in a {
        if value != b[i] do return false
    }
    return true
}

load_preferences :: proc(ui: ^Desktop, raw: string) -> bool {
    mem.dynamic_arena_free_all(&ui.settings_memory)
    ui.preferences = {}
    if json.unmarshal_string(raw, &ui.preferences, .JSON, mem.dynamic_arena_allocator(&ui.settings_memory)) != nil {
        ui.preferences = {}
        ui.loaded = false
        return false
    }
    ui.loaded = true
    ui.dirty = false
    ui.preferences.reply_models = make([]Model, len(ui.preferences.models)+len(ui.preferences.antigravity_models),
        mem.dynamic_arena_allocator(&ui.settings_memory))
    copy(ui.preferences.reply_models, ui.preferences.models)
    copy(ui.preferences.reply_models[len(ui.preferences.models):], ui.preferences.antigravity_models)
    set_model(ui.reply, ui.preferences.reply_models, ui.preferences.reply_model)
    set_model(ui.memory, ui.preferences.models, ui.preferences.memory_model)
    configure_model(ui.reply, selected_model(ui, ui.reply.model), ui.preferences.reply_effort, ui.preferences.reply_fast)
    configure_model(ui.memory, selected_model(ui, ui.memory.model), ui.preferences.memory_effort, ui.preferences.memory_fast)
    update_host_labels(ui)
    return true
}

set_model :: proc(row: Model_Controls, models: []Model, model_id: string) {
    combo_reset(row.model)
    chosen := 0 if model_id == "" && len(models) > 0 else -1
    for model, i in models {
        combo_add(row.model, model.label if model.label != "" else model.id)
        if model.id == model_id do chosen = i
    }
    combo_select(row.model, chosen)
}

selected_model :: proc(ui: ^Desktop, handle: win.HWND) -> Model {
    index := combo_index(handle)
    models := ui.preferences.reply_models if handle == ui.reply.model else ui.preferences.models
    if index < 0 || index >= len(models) do return {}
    return models[index]
}

configure_model :: proc(row: Model_Controls, model: Model, effort: string, fast: bool) {
    combo_reset(row.effort)
    combo_add(row.effort, "既定")
    chosen := 0
    for level, i in model.efforts {
        label := level
        switch level {
        case "none": label = "なし"
        case "minimal": label = "最小"
        case "low": label = "低"
        case "medium": label = "中"
        case "high": label = "高"
        case "xhigh": label = "最高"
        }
        combo_add(row.effort, label)
        if level == effort do chosen = i + 1
    }
    combo_select(row.effort, chosen)
    set_checked(row.fast, model.fast && fast)
}

row_selection :: proc(ui: ^Desktop, row: Model_Controls) -> (model_id, effort: string, fast: bool) {
    model := selected_model(ui, row.model)
    index := combo_index(row.effort) - 1
    if index >= 0 && index < len(model.efforts) do effort = model.efforts[index]
    return model.id, effort, model.fast && checked(row.fast)
}

selected_preferences :: proc(ui: ^Desktop) -> Selection {
    selection := Selection{revision = ui.preferences.revision}
    selection.reply_model, selection.reply_effort, selection.reply_fast = row_selection(ui, ui.reply)
    selection.memory_model, selection.memory_effort, selection.memory_fast = row_selection(ui, ui.memory)
    return selection
}

preferences_changed :: proc(ui: ^Desktop) {
    selection := selected_preferences(ui)
    saved := ui.preferences
    ui.dirty = selection.reply_model != saved.reply_model || selection.reply_effort != saved.reply_effort ||
        selection.reply_fast != saved.reply_fast || selection.memory_model != saved.memory_model ||
        selection.memory_effort != saved.memory_effort || selection.memory_fast != saved.memory_fast
    feedback(ui, "未保存の変更があります。" if ui.dirty else "")
    update_enabled(ui)
}

save_preferences :: proc(ui: ^Desktop) {
    selection := selected_preferences(ui)
    if !ui.loaded || selection.reply_model == "" || selection.memory_model == "" do return
    raw, err := json.marshal(selection, allocator = context.temp_allocator)
    if err != nil {
        feedback(ui, "設定を保存できませんでした。", .Error)
        return
    }
    begin_job(ui, .Save, string(raw))
}

update_host_labels :: proc(ui: ^Desktop) {
    host := ui.host
    state := "停止中"
    if host.running {
        state = "稼働中"
    } else if host.status != "" {
        state = host.status
    }
    set_text(ui.status, state)
    update_connection_note(ui)
    set_text(ui.account, "ChatGPT にログイン済み" if host.authenticated else "ChatGPT にログインするとモデル設定を利用できます。")
    set_text(ui.login, "ログイン済み" if host.authenticated else "ChatGPT にログイン")
    set_text(ui.start, "起動済み" if host.running else "ホストを起動")
    if ui.tray_present do tray_icon(ui, win.NIM_MODIFY)
    win.InvalidateRect(ui.window, nil, false)
}

update_connection_note :: proc(ui: ^Desktop) {
    host := ui.host
    address := selected_address(ui)
    if host.running && host.ipv4 != "" && host.port > 0 {
        detail := "（この PC のみ）" if host.ipv4 == "127.0.0.1" else ""
        set_text(ui.connection_note, fmt.tprintf("接続先  %s:%d%s", host.ipv4, host.port, detail))
    } else if address == "127.0.0.1" || address == "" {
        set_text(ui.connection_note, "スマホで利用する場合は Tailscale の IPv4 を選んでください。")
    } else {
        set_text(ui.connection_note, "Tailscale 経由でスマホから接続できます。")
    }
}

update_enabled :: proc(ui: ^Desktop) {
    busy := ui.worker != nil || ui.host.update_state == "applying"
    available := !busy && ui.host.authenticated
    enable(ui.address, !busy && !ui.host.running && combo_index(ui.address) >= 0)
    enable(ui.start, available && !ui.dirty && ui.host.settings_revision != "" && !ui.host.running &&
        combo_index(ui.address) >= 0 && ui.api.start_host != nil)
    enable(ui.login, !busy && !ui.host.authenticated && ui.api.login != nil)
    enable(ui.copy_token, !busy && ui.host.running && ui.api.device_token != nil)
    for row in ([]Model_Controls{ui.reply, ui.memory}) {
        model := selected_model(ui, row.model)
        models := ui.preferences.reply_models if row.model == ui.reply.model else ui.preferences.models
        enable(row.model, available && ui.loaded && len(models) > 0)
        enable(row.effort, available && len(model.efforts) > 0)
        enable(row.fast, available && model.fast)
    }
    enable(ui.refresh, available && ui.api.preferences != nil)
    needs_save := ui.preferences.revision == ""
    enable(ui.save, available && (ui.dirty || needs_save) && selected_model(ui, ui.reply.model).id != "" &&
        selected_model(ui, ui.memory.model).id != "" && ui.api.save_preferences != nil)
    enable(ui.usage, ui.host.authenticated)
    enable(ui.github_button, ui.github.registered && ui.host.update_state != "applying")
    refresh_update_controls(ui)
}

enable :: proc(control: win.HWND, enabled: bool) {
    win.EnableWindow(control, win.BOOL(enabled))
}

update_addresses :: proc(ui: ^Desktop, next: Host_Status) {
    previous := selected_address(ui)
    selected := 0
    match := next.ipv4 if next.ipv4 != "" else previous
    combo_reset(ui.address)
    configured_found := false
    for address, index in next.addresses {
        combo_add(ui.address, address_label(address))
        if address == match do selected = index
        if address == next.ipv4 do configured_found = true
    }
    if !configured_found && next.ipv4 != "" {
        combo_add(ui.address, address_label(next.ipv4))
        selected = len(next.addresses)
    }
    combo_select(ui.address, selected)
}

address_label :: proc(address: string) -> string {
    return "127.0.0.1（この PC のみ）" if address == "127.0.0.1" else address
}

selected_address :: proc(ui: ^Desktop) -> string {
    index := combo_index(ui.address)
    if index < 0 do return ""
    if index < len(ui.host.addresses) do return ui.host.addresses[index]
    return ui.host.ipv4
}
