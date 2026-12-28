package desktop

import "core:fmt"
import "core:strings"
import win "core:sys/windows"

Update_Controls :: struct {
    heading, version, detail, check, action: win.HWND,
    notified_available, notified_ready: string,
}

Update_View :: struct {
    detail, check_label, action_label: string,
    can_check, can_act: bool,
}

update_ready :: proc(host: Host_Status) -> bool {
    return host.update_state == "ready" || host.update_state == "busy"
}

update_view :: proc(ui: ^Desktop) -> Update_View {
    host := ui.host
    view := Update_View{check_label = "更新を確認", action_label = "更新して再起動", can_check = ui.api.update != nil}
    next_version := host.update_version
    if !host.installed do view.action_label = "セットアップ"
    switch host.update_state {
    case "portable":
        view.detail = "インストールすると、アプリから更新できます。"
        view.can_act = true
    case "checking":
        view.detail = "更新を確認しています…"
        view.check_label = "確認中…"
        view.can_check = false
    case "setup":
        view.detail = "セットアップを開いています…"
        view.can_check = false
    case "current":
        view.detail = "最新バージョンを使用しています。"
    case "available":
        view.detail = fmt.tprintf("%s をダウンロードできます。", next_version) if next_version != "" else "新しいバージョンがあります。"
        view.action_label = "ダウンロード"
        view.can_act = true
    case "downloading":
        view.detail = "更新をダウンロードしています…"
        view.action_label = "ダウンロード中…"
        view.can_check = false
    case "ready", "busy":
        view.detail = fmt.tprintf("%s の準備ができました。", next_version) if next_version != "" else "更新の準備ができました。"
        view.can_act = true
    case "applying":
        view.detail = "更新を適用しています…"
        view.action_label = "更新中…"
        view.can_check = false
    case "error":
        view.detail = "更新を確認できませんでした。"
    case:
        view.detail = ""
    }
    if host.update_message != "" do view.detail = host.update_message
    if update_ready(host) {
        if ui.dirty {
            view.detail = "変更を保存すると、更新して再起動できます。"
            view.can_act = false
        } else if ui.worker != nil {
            view.detail = "現在の操作が完了すると更新できます。"
            view.can_act = false
        } else if github_blocks_restart(ui) {
            view.detail = "GitHub バックアップの設定を終えてから更新できます。"
            view.can_act = false
        }
    }
    if ui.api.update == nil do view.can_act = false
    return view
}

refresh_update_controls :: proc(ui: ^Desktop) {
    view := update_view(ui)
    version := fmt.tprintf("バージョン %s", ui.host.version) if ui.host.version != "" else ""
    set_text(ui.updates.version, version)
    set_text(ui.updates.detail, view.detail)
    set_text(ui.updates.check, view.check_label)
    set_text(ui.updates.action, view.action_label)
    enable(ui.updates.check, view.can_check)
    enable(ui.updates.action, view.can_act)
    win.InvalidateRect(ui.updates.detail, nil, true)
}

request_update :: proc(ui: ^Desktop, apply: bool) {
    if ui.api.update == nil || ui.exiting do return
    view := update_view(ui)
    if (apply && view.can_act) || (!apply && view.can_check) {
        ui.api.update(ui.api.user_data, apply)
        refresh_host(ui)
    }
}

append_update_menu :: proc(ui: ^Desktop, menu: win.HMENU) {
    if ui.api.update == nil do return
    view := update_view(ui)
    win.AppendMenuW(menu, win.MF_STRING | (0 if view.can_check else win.MF_GRAYED), ID_TRAY_UPDATE_CHECK, wide(view.check_label))
    if ui.host.update_state == "portable" || ui.host.update_state == "available" || update_ready(ui.host) {
        win.AppendMenuW(menu, win.MF_STRING | (0 if view.can_act else win.MF_GRAYED), ID_TRAY_UPDATE_ACTION, wide(view.action_label))
    }
    win.AppendMenuW(menu, win.MF_SEPARATOR, 0, nil)
}

notify_update_status :: proc(ui: ^Desktop) {
    ready := ui.host.update_state == "ready"
    available := ui.host.installed && ui.host.update_state == "available"
    if !ui.tray_present || (!ready && !available) do return
    version := ui.host.update_version
    key := version if version != "" else ui.host.update_state
    announced := &ui.updates.notified_ready if ready else &ui.updates.notified_available
    if announced^ == key do return

    NIIF_USER :: 0x00000004
    NIIF_NOSOUND :: 0x00000010
    NIIF_RESPECT_QUIET_TIME :: 0x00000080
    notification := win.NOTIFYICONDATAW{
        cbSize = size_of(win.NOTIFYICONDATAW),
        hWnd = ui.window,
        uID = TRAY_ID,
        uFlags = win.NIF_INFO,
        dwInfoFlags = NIIF_USER | NIIF_NOSOUND | NIIF_RESPECT_QUIET_TIME,
        hBalloonIcon = ui.icon,
    }
    _ = win.utf8_to_wstring(notification.szInfoTitle[:], "Conversation の更新")
    name := version if version != "" else "更新"
    text := "新しいバージョンをダウンロードできます。"
    if ready {
        text = fmt.tprintf("%s の準備ができました。アプリを開いて適用できます。", name)
    } else if version != "" {
        text = fmt.tprintf("新版 %s をダウンロードできます。", version)
    }
    _ = win.utf8_to_wstring(notification.szInfo[:], text)
    if win.Shell_NotifyIconW(win.NIM_MODIFY, &notification) {
        delete(announced^)
        announced^ = strings.clone(key)
    }
}
