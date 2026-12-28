package main

import "desktop"
import "updater"
import "core:path/filepath"
import "core:sync"
import "core:strings"
import "core:os"
import win "core:sys/windows"
import "core:thread"
import "core:time"

UPDATE_PERIOD :: 8*time.Hour

open_pc_release :: proc(url: string) -> bool {
    return uintptr(win.ShellExecuteW(nil, win.utf8_to_wstring("open"), win.utf8_to_wstring(url), nil, nil, win.SW_SHOWNORMAL)) > 32
}

// The installer owns this entire tree. A custom --data under current or
// packages must not be treated as safe to replace, even if the caller chose it.
inside_installation :: proc(absolute, root: string) -> bool {
    current := absolute
    for current != "" {
        if strings.equal_fold(current, root) do return true
        parent := os.dir(current)
        if current == parent do break
        current = parent
    }
    return false
}

// Only the worker owns the offer and touches the network. ui.gate protects
// the command slot and the short status strings displayed by the window.
Desktop_Updates :: struct {
    installation: updater.Installation,
    installed, tray_only, exit: bool,
    state, message, version: string,
    wake: sync.Sema,
    worker: ^thread.Thread,
}

begin_updates :: proc(ui: ^Desktop_State, tray_only: bool) {
    updates := &ui.updates
    updates.installation, updates.installed = updater.installation()
    updates.tray_only = tray_only
    updates.state = "checking" if updates.installed else "portable"
    updates.worker = thread.create_and_start_with_poly_data(ui, update_worker, name="Conversation updates")
    if updates.worker == nil {
        updates.state = "error"
        updates.message = "更新処理を開始できませんでした。"
    }
}

finish_updates :: proc(ui: ^Desktop_State) {
    if worker := ui.updates.worker; worker != nil {
        thread.join(worker)
        thread.destroy(worker)
    }
    updater.destroy_installation(ui.updates.installation)
}

// The caller holds ui.gate until the snapshot has been serialized.
update_snapshot :: proc(ui: ^Desktop_State, snapshot: ^desktop.Host_Status) {
    updates := &ui.updates
    snapshot.version = updater.version()
    snapshot.installed = updates.installed
    snapshot.update_state = updates.state
    snapshot.update_message = updates.message
    snapshot.update_version = updates.version
    snapshot.update_exit = updates.exit
}

gui_update :: proc(data: rawptr, apply: bool) {
    ui := cast(^Desktop_State)data
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    u := &ui.updates
    if ui.stopping || u.worker == nil || u.exit do return
    switch u.state {
    case "checking", "downloading", "applying", "setup": return
    }
    u.message = ""
    if !apply {
        u.state = "checking"
    } else if !u.installed {
        u.state = "setup"
    } else if u.state == "available" {
        u.state = "downloading"
    } else if u.state == "ready" || u.state == "busy" {
        if ui.starting {
            u.state, u.message = "busy", "ホストの起動が終わってから再試行してください。"
            return
        }
        u.state = "applying"
    } else {
        return
    }
    sync.sema_post(&u.wake)
}

update_cancelled :: proc(data: rawptr) -> bool {
    ui := cast(^Desktop_State)data
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    return ui.stopping
}

update_status :: proc(ui: ^Desktop_State, offer: updater.Offer, state: string, message := "") {
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    ui.updates.version = offer.version
    ui.updates.state = state
    ui.updates.message = message
}

update_worker :: proc(ui: ^Desktop_State) {
    u := &ui.updates
    offer: updater.Offer
    defer updater.destroy_offer(offer)
    first := true
    for {
        defer free_all(context.temp_allocator)
        automatic := first && u.installed
        first = false
        if !automatic {
            if u.installed {
                automatic = !sync.sema_wait_with_timeout(&u.wake, UPDATE_PERIOD)
            } else {
                sync.sema_wait(&u.wake)
            }
        }

        action: string
        {
            sync.mutex_lock(&ui.gate)
            defer sync.mutex_unlock(&ui.gate)
            if ui.stopping do return
            if automatic {
                // Do not invalidate an already staged package while the
                // operator is deciding when to restart.
                if u.state == "ready" || u.state == "busy" do continue
                if u.state == "downloading" || u.state == "applying" do continue
                u.state, u.message = "checking", ""
            }
            action = u.state
        }
        switch action {
        case "checking":
            latest, err := updater.check(u.installation, update_cancelled, ui)
            if err != "" {
                updater.destroy_offer(latest)
                update_status(ui, offer, "error", "更新の確認に失敗しました。時間をおいて再試行してください。")
                continue
            }
            previous := offer
            offer = latest
            if !u.installed {
                message := "新しい版はありません。自動確認にはセットアップ版が必要です。"
                if offer.version != "" do message = "公開中の新版をセットアップできます。"
                update_status(ui, offer, "portable", message)
            } else {
                update_status(ui, offer, "current" if offer.version == "" else "available")
            }
            updater.destroy_offer(previous)
        case "setup":
            // A loose ZIP has no Update.exe or managed install directory.
            // Only open the public release page on an explicit user action.
            when #config(CONVERSATION_OFFLINE_TEST, false) {
                update_status(ui, offer, "portable", "オフライン試験ではブラウザーを開きません。")
            } else {
                url := offer.setup_url if offer.setup_url != "" else "https://github.com/tekewo000/Conversation/releases"
                message := "配布ページで PC 版の Setup.exe を選んでください。"
                if !open_pc_release(url) do message = "配布ページを開けませんでした。"
                update_status(ui, offer, "portable", message)
            }
        case "downloading":
            path, err := updater.stage(u.installation, offer, update_cancelled, ui)
            defer if path != "" do delete(path)
            if err == "" && path != "" {
                update_status(ui, offer, "ready")
            } else {
                update_status(ui, offer, "available", "ダウンロードか検証に失敗しました。再試行してください。")
            }
        case "applying":
            apply_update(ui, offer)
            // Keep the strings backing the GUI snapshot alive until shutdown.
        }
    }
}

// A live request owns its socket until completion. A client in the middle of
// uploading a person can be between chunks, so defer while it is connected.
// Holding the gate through the handoff closes the check-to-launch race.
can_restart :: proc(h: ^Host) -> bool {
    if h.stopping || h.clients != 0 || host_busy(h) do return false
    for _, result in h.backup_results {
        if result.running do return false
    }
    return true
}

apply_update :: proc(ui: ^Desktop_State, offer: updater.Offer) {
    h := ui.host
    if !sync.mutex_try_lock(&h.gate) {
        update_status(ui, offer, "busy", "処理が終わってからもう一度押してください。")
        return
    }
    defer sync.mutex_unlock(&h.gate)
    if !can_restart(h) {
        update_status(ui, offer, "busy", "通信や保存が終わってからもう一度押してください。")
        return
    }
    if update_cancelled(ui) do return
    directory, err := filepath.abs(h.directory, context.temp_allocator)
    if err != nil {
        update_status(ui, offer, "error", "データの保存先を確認できませんでした。")
        return
    }
    if inside_installation(directory, ui.updates.installation.root) {
        update_status(ui, offer, "error", "データの保存先をインストール先の外に移してください。")
        return
    }
    args := make([dynamic]string, context.temp_allocator)
    append(&args, "--tray" if ui.updates.tray_only else "--gui", "--data", directory)
    if ui.assets != "" {
        assets, path_err := filepath.abs(ui.assets, context.temp_allocator)
        if path_err != nil {
            update_status(ui, offer, "error", "検索モデルの保存先を確認できませんでした。")
            return
        }
        append(&args, "--assets", assets)
    }
    if problem := updater.launch(ui.updates.installation, offer, args[:]); problem != "" {
        update_status(ui, offer, "error", "更新を開始できませんでした。現在の版を引き続き使用できます。")
        return
    }
    h.stopping = true
    sync.mutex_lock(&ui.gate)
    ui.updates.exit = true
    sync.mutex_unlock(&ui.gate)
}
