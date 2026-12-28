package desktop

import "base:runtime"
import "core:fmt"
import "core:mem"
import win "core:sys/windows"

GITHUB_WINDOW_CLASS :: "Conversation.Daemon.GitHub"
GITHUB_TITLE :: "GitHub バックアップ"
GITHUB_WINDOW_STYLE :: win.WS_POPUP | win.WS_CAPTION | win.WS_SYSMENU | win.WS_CLIPCHILDREN
GITHUB_WINDOW_EX_STYLE :: win.WS_EX_DLGMODALFRAME | win.WS_EX_CONTROLPARENT
GITHUB_JOB_TIMER :: 1
GITHUB_POLL_TIMER :: 2
ID_GITHUB_PERSON :: 301
ID_GITHUB_TOKEN :: 302
ID_GITHUB_CREATE_TOKEN :: 303
ID_GITHUB_CONFIGURE :: 304
ID_GITHUB_BACKUP :: 305
ID_GITHUB_REFRESH :: 306
ID_GITHUB_CLOSE :: 307
ID_GITHUB_REPO :: 308
ID_GITHUB_STATUS :: 309
ID_GITHUB_GUIDE :: 310
ID_GITHUB_FEEDBACK :: 311

register_github_window :: proc(ui: ^Desktop) {
    if ui.api.github_people == nil do return
    class := win.WNDCLASSEXW{
        cbSize = size_of(win.WNDCLASSEXW),
        lpfnWndProc = github_window_proc,
        hInstance = ui.instance,
        hIcon = ui.icon,
        hIconSm = ui.icon,
        hCursor = win.LoadCursorW(nil, win.LPCWSTR(win.MAKEINTRESOURCEW(32512))),
        lpszClassName = wide(GITHUB_WINDOW_CLASS),
    }
    ui.github.registered = win.RegisterClassExW(&class) != 0
}

open_github_window :: proc(ui: ^Desktop) {
    dialog := &ui.github
    if dialog.window != nil {
        win.SetForegroundWindow(dialog.window)
        return
    }
    if !dialog.registered || ui.exiting || ui.host.update_state == "applying" do return
    dialog.selected_index = -1
    if win.CreateWindowExW(GITHUB_WINDOW_EX_STYLE, wide(GITHUB_WINDOW_CLASS), wide(GITHUB_TITLE), GITHUB_WINDOW_STYLE,
        0, 0, 610, 366, ui.window, nil, ui.instance, ui) == nil {
        feedback(ui, "GitHub バックアップの設定画面を開けませんでした。", .Error)
        return
    }
    create_github_controls(ui)
    owner: win.RECT
    win.GetWindowRect(ui.window, &owner)
    position_github(dialog, owner, true)
    win.EnableWindow(ui.window, false)
    begin_github_job(ui, .List, announce = true)
    win.SetTimer(dialog.window, GITHUB_POLL_TIMER, 1500, nil)
    win.ShowWindow(dialog.window, win.SW_SHOW)
    win.SetForegroundWindow(dialog.window)
}

request_close_github :: proc(ui: ^Desktop, exit_app := false) -> bool {
    dialog := &ui.github
    if dialog.window == nil do return true
    if dialog.worker != nil do return false
    question := ""
    if dialog.token_filled {
        question = "入力したトークンを消去して設定画面を閉じますか？"
    } else if github_selected(dialog).running {
        if exit_app {
            github_feedback(dialog, "バックアップが終わってから終了してください。")
            win.SetForegroundWindow(dialog.window)
            return false
        }
        question = "バックアップは継続します。設定画面を閉じますか？"
    }
    if question != "" {
        if win.MessageBoxW(dialog.window, wide(question), wide(GITHUB_TITLE),
            win.MB_ICONQUESTION | win.MB_YESNO | win.MB_DEFBUTTON2) != win.IDYES {
            return false
        }
    }
    destroy_github_window(ui)
    return true
}

destroy_github_window :: proc(ui: ^Desktop) {
    if ui.github.window != nil {
        clear_github_token(&ui.github)
        win.DestroyWindow(ui.github.window)
    }
}

github_window_proc :: proc "system" (window: win.HWND, message: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
    if message == win.WM_NCCREATE {
        creation := (^win.CREATESTRUCTW)(uintptr(lparam))
        ui := (^Desktop)(creation.lpCreateParams)
        ui.github.window = window
        ui.github.dpi = max(1, i32(win.GetDpiForWindow(window)))
        win.SetWindowLongPtrW(window, win.GWLP_USERDATA, win.LONG_PTR(uintptr(ui)))
        return win.DefWindowProcW(window, message, wparam, lparam)
    }
    ui := (^Desktop)(uintptr(win.GetWindowLongPtrW(window, win.GWLP_USERDATA)))
    if ui == nil do return win.DefWindowProcW(window, message, wparam, lparam)
    context = runtime.default_context()
    context.temp_allocator = mem.dynamic_arena_allocator(&ui.scratch)
    dialog := &ui.github
    switch message {
    case win.WM_COMMAND:
        handle_github_command(ui, win.UINT(wparam & 0xffff), win.UINT((wparam >> 16) & 0xffff))
        return 0
    case win.WM_CLOSE:
        _ = request_close_github(ui)
        return 0
    case win.WM_DESTROY:
        win.KillTimer(window, GITHUB_JOB_TIMER)
        win.KillTimer(window, GITHUB_POLL_TIMER)
        dialog.window = nil
        dialog.token = nil
        dialog.person = nil
        dialog.token_filled = false
        dialog.list_error = false
        dialog.selected_index = -1
        dialog.followups = 0
        dialog.people = {}
        mem.dynamic_arena_free_all(&dialog.people_memory)
        delete_github_fonts(dialog)
        if !ui.exiting {
            win.EnableWindow(ui.window, true)
            refresh_update_controls(ui)
            win.SetFocus(ui.github_button)
        }
        return 0
    case win.WM_TIMER:
        if wparam == GITHUB_JOB_TIMER {
            finish_github_job(ui)
        } else if wparam == GITHUB_POLL_TIMER && dialog.worker == nil && !dialog.token_filled {
            if dialog.followups > 0 || github_selected(dialog).running {
                if dialog.followups > 0 do dialog.followups -= 1
                begin_github_job(ui, .List)
            }
        }
        return 0
    case win.WM_DPICHANGED:
        dialog.dpi = max(1, i32(wparam & 0xffff))
        if dialog.person != nil {
            refresh_github_fonts(dialog)
            position_github(dialog, (^win.RECT)(uintptr(lparam))^, false)
        }
        return 0
    case win.WM_SIZE:
        if dialog.person != nil do layout_github(dialog)
        return 0
    case win.WM_ERASEBKGND:
        return 1
    case win.WM_PAINT:
        paint_github(ui)
        return 0
    case win.WM_CTLCOLORSTATIC:
        return color_github_label(ui, win.HDC(uintptr(wparam)), win.HWND(uintptr(lparam)))
    }
    return win.DefWindowProcW(window, message, wparam, lparam)
}

handle_github_command :: proc(ui: ^Desktop, id, event: win.UINT) {
    dialog := &ui.github
    person := github_selected(dialog)
    switch id {
    case ID_GITHUB_PERSON:
        if event == win.CBN_SELCHANGE {
            if win.IsWindowEnabled(dialog.person) {
                dialog.selected_index = combo_index(dialog.person)
                clear_github_token(dialog)
                github_feedback(dialog, "")
                refresh_github_controls(ui)
            } else {
                combo_select(dialog.person, dialog.selected_index)
            }
        }
    case ID_GITHUB_TOKEN:
        if event == win.EN_CHANGE && !dialog.clearing_token {
            win.SendMessageW(dialog.token, win.EM_EMPTYUNDOBUFFER, 0, 0)
            dialog.token_filled = win.GetWindowTextLengthW(dialog.token) > 0
            refresh_github_controls(ui)
        }
    case ID_GITHUB_CREATE_TOKEN:
        if event == win.BN_CLICKED && win.IsWindowEnabled(dialog.create_token) {
            result := win.ShellExecuteW(dialog.window, wide("open"), wide(GITHUB_CREATE_TOKEN_URL), nil, nil, win.SW_SHOWNORMAL)
            if uintptr(result) <= 32 do github_feedback(dialog, "ブラウザーを開けませんでした。", .Error)
        }
    case ID_GITHUB_CONFIGURE, win.IDOK:
        if event == win.BN_CLICKED && win.IsWindowEnabled(dialog.configure) {
            valid := read_github_token(dialog)
            clear_github_token(dialog)
            if valid {
                begin_github_job(ui, .Configure, person.id)
            } else {
                github_feedback(dialog, "GitHub のトークンを貼り付けてください。", .Error)
                refresh_github_controls(ui)
            }
        }
    case ID_GITHUB_BACKUP:
        if event == win.BN_CLICKED && win.IsWindowEnabled(dialog.backup) do begin_github_job(ui, .Backup, person.id)
    case ID_GITHUB_REFRESH:
        if event == win.BN_CLICKED && win.IsWindowEnabled(dialog.refresh) {
            begin_github_job(ui, .List, announce = true)
        }
    case ID_GITHUB_CLOSE, win.IDCANCEL:
        if event == win.BN_CLICKED do _ = request_close_github(ui)
    }
}

refresh_github_controls :: proc(ui: ^Desktop) {
    dialog := &ui.github
    if dialog.window == nil do return
    person := github_selected(dialog)
    working := dialog.worker != nil
    configured := person.enabled && person.status != "not_configured"
    has_repo := person.id != "" && person.repository != ""
    editable := !working && !person.running && has_repo && ui.api.github_configure != nil
    enable(dialog.person, !working && !dialog.token_filled && !person.running && len(dialog.people.people) > 0)
    enable(dialog.token, editable)
    enable(dialog.create_token, editable)
    enable(dialog.configure, editable && dialog.token_filled)
    enable(dialog.backup, !working && !dialog.token_filled && !person.running && has_repo && configured &&
        dialog.people.running && ui.api.github_backup != nil)
    enable(dialog.refresh, !working && !dialog.token_filled)
    enable(dialog.close, !working)

    if has_repo {
        set_text(dialog.repo, fmt.tprintf("保管先  %s", person.repository))
    } else {
        set_text(dialog.repo, "保管先が登録されていません。" if person.id != "" else "スマホから移行済みの人物がここに表示されます。")
    }
    if person.id == "" {
        set_text(dialog.status, "")
    } else {
        status := github_status(person.status)
        if person.status == "ready" && !dialog.people.running do status = "PC ホストを起動するとバックアップできます"
        if configured do status = fmt.tprintf("トークン登録済み  ·  %s", status)
        if person.cursor > 0 do status = fmt.tprintf("%s  ·  同期済みの最終番号 %d", status, person.cursor)
        set_text(dialog.status, status)
    }
    set_text(dialog.configure, "確認して差し替え" if configured else "確認して保存")
    refresh_update_controls(ui)
}

github_feedback :: proc(dialog: ^GitHub_Dialog, text: string, tone: Tone = .Normal) {
    dialog.list_error = false
    dialog.tone = tone
    set_text(dialog.feedback, text)
    win.InvalidateRect(dialog.feedback, nil, true)
}

create_github_controls :: proc(ui: ^Desktop) {
    g := &ui.github
    g.person_label = github_control(ui, "STATIC", "移行済みの人物", win.SS_NOPREFIX, 0)
    g.person = github_control(ui, "COMBOBOX", "", win.WS_TABSTOP | win.WS_VSCROLL | win.CBS_DROPDOWNLIST | win.CBS_HASSTRINGS, ID_GITHUB_PERSON)
    g.refresh = github_control(ui, "BUTTON", "再読み込み", win.WS_TABSTOP, ID_GITHUB_REFRESH)
    g.repo = github_control(ui, "STATIC", "", win.SS_NOPREFIX | win.SS_ENDELLIPSIS, ID_GITHUB_REPO)
    g.status = github_control(ui, "STATIC", "", win.SS_NOPREFIX | win.SS_ENDELLIPSIS, ID_GITHUB_STATUS)
    g.token_label = github_control(ui, "STATIC", "アクセストークン", win.SS_NOPREFIX, 0)
    g.token = github_control(ui, "EDIT", "", win.WS_BORDER | win.WS_TABSTOP | win.ES_PASSWORD | win.ES_AUTOHSCROLL, ID_GITHUB_TOKEN)
    win.SendMessageW(g.token, win.EM_SETLIMITTEXT, GITHUB_TOKEN_LIMIT, 0)
    g.create_token = github_control(ui, "BUTTON", "GitHub でトークンを作成", win.WS_TABSTOP, ID_GITHUB_CREATE_TOKEN)
    g.configure = github_control(ui, "BUTTON", "確認して保存", win.WS_TABSTOP, ID_GITHUB_CONFIGURE)
    g.guide = github_control(ui, "STATIC", "保管先のリポジトリだけを選び、Contents は読み取りと書き込み、\nMetadata は読み取りに設定してください。", win.SS_NOPREFIX, ID_GITHUB_GUIDE)
    g.feedback = github_control(ui, "STATIC", "", win.SS_NOPREFIX, ID_GITHUB_FEEDBACK)
    g.backup = github_control(ui, "BUTTON", "今すぐバックアップ", win.WS_TABSTOP, ID_GITHUB_BACKUP)
    g.close = github_control(ui, "BUTTON", "閉じる", win.WS_TABSTOP, ID_GITHUB_CLOSE)
    refresh_github_fonts(g)
}

github_control :: proc(ui: ^Desktop, class, text: string, style: win.DWORD, id: int) -> win.HWND {
    return win.CreateWindowExW(0, wide(class), wide(text), win.WS_CHILD | win.WS_VISIBLE | style,
        0, 0, 0, 0, ui.github.window, win.HMENU(uintptr(id)), ui.instance, nil)
}

github_scale :: proc(dialog: ^GitHub_Dialog, value: i32) -> i32 {return (value * dialog.dpi + 48) / 96}

position_github :: proc(dialog: ^GitHub_Dialog, anchor: win.RECT, center: bool) {
    area := win.RECT{right = github_scale(dialog, 592), bottom = github_scale(dialog, 326)}
    win.AdjustWindowRectExForDpi(&area, GITHUB_WINDOW_STYLE, false, GITHUB_WINDOW_EX_STYLE, win.UINT(dialog.dpi))
    width, height := area.right - area.left, area.bottom - area.top
    x, y := anchor.left, anchor.top
    if center {
        x += (anchor.right - anchor.left - width) / 2
        y += (anchor.bottom - anchor.top - height) / 2
    }
    reference := anchor
    monitor := win.MonitorFromRect(&reference, .MONITOR_DEFAULTTONEAREST)
    info := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
    if win.GetMonitorInfoW(monitor, &info) {
        work := info.rcWork
        width = min(width, work.right - work.left)
        height = min(height, work.bottom - work.top)
        x = clamp(x, work.left, work.right - width)
        y = clamp(y, work.top, work.bottom - height)
    }
    win.SetWindowPos(dialog.window, nil, x, y, width, height, win.SWP_NOACTIVATE | win.SWP_NOZORDER)
    layout_github(dialog)
}

layout_github :: proc(g: ^GitHub_Dialog) {
    bounds: win.RECT
    win.GetClientRect(g.window, &bounds)
    right := bounds.right * 96 / g.dpi - 24
    github_place(g, g.person_label, 24, 20, right - 24, 24)
    github_place(g, g.person, 24, 49, right - 142, 220)
    github_place(g, g.refresh, right - 104, 46, 104, 31)
    github_place(g, g.repo, 24, 87, right - 24, 20)
    github_place(g, g.status, 24, 111, right - 24, 21)
    github_place(g, g.token_label, 24, 154, right - 200, 24)
    github_place(g, g.create_token, right - 174, 147, 174, 31)
    github_place(g, g.token, 24, 188, right - 165, 29)
    github_place(g, g.configure, right - 127, 186, 127, 32)
    github_place(g, g.guide, 24, 229, right - 24, 38)
    github_place(g, g.feedback, 24, 282, right - 248, 39)
    github_place(g, g.backup, right - 214, 278, 144, 33)
    github_place(g, g.close, right - 60, 278, 60, 33)
    win.InvalidateRect(g.window, nil, false)
}

github_place :: proc(g: ^GitHub_Dialog, handle: win.HWND, x, y, width, height: i32) {
    win.MoveWindow(handle, github_scale(g, x), github_scale(g, y), github_scale(g, max(26, width)), github_scale(g, height), true)
}

refresh_github_fonts :: proc(g: ^GitHub_Dialog) {
    previous := [2]win.HFONT{g.font, g.heading_font}
    g.font = make_system_font(g.dpi, 14, 400)
    g.heading_font = make_system_font(g.dpi, 15, 650)
    for handle in ([]win.HWND{g.person, g.repo, g.status, g.token, g.guide, g.feedback, g.refresh, g.create_token, g.configure, g.backup, g.close}) {
        set_font(handle, g.font)
    }
    set_font(g.person_label, g.heading_font)
    set_font(g.token_label, g.heading_font)
    win.SendMessageW(g.person, win.CB_SETITEMHEIGHT, win.WPARAM(max(uintptr)), win.LPARAM(github_scale(g, 22)))
    win.SendMessageW(g.person, win.CB_SETITEMHEIGHT, 0, win.LPARAM(github_scale(g, 25)))
    for font in previous {
        if font != nil do win.DeleteObject(win.HGDIOBJ(font))
    }
}

delete_github_fonts :: proc(g: ^GitHub_Dialog) {
    if g.font != nil do win.DeleteObject(win.HGDIOBJ(g.font))
    if g.heading_font != nil do win.DeleteObject(win.HGDIOBJ(g.heading_font))
    g.font, g.heading_font = nil, nil
}

paint_github :: proc(ui: ^Desktop) {
    dialog := &ui.github
    paint: win.PAINTSTRUCT
    dc := win.BeginPaint(dialog.window, &paint)
    defer win.EndPaint(dialog.window, &paint)
    win.FillRect(dc, &paint.rcPaint, ui.card_brush)
    bounds: win.RECT
    win.GetClientRect(dialog.window, &bounds)
    edge := github_scale(dialog, 24)
    middle := github_scale(dialog, 138)
    line := win.RECT{edge, middle, bounds.right - edge, middle + 1}
    win.FillRect(dc, &line, ui.edge_brush)
}

color_github_label :: proc(ui: ^Desktop, dc: win.HDC, handle: win.HWND) -> win.LRESULT {
    dialog := &ui.github
    text := Color_Text
    if handle == dialog.status || handle == dialog.guide do text = Color_Note
    if handle == dialog.feedback {
        switch dialog.tone {
        case .Normal: text = Color_Note
        case .Error: text = Color_Error
        case .Success: text = Color_Running_Text
        }
    }
    if ui.high_contrast do text = win.GetSysColor(win.COLOR_WINDOWTEXT)
    win.SetTextColor(dc, text)
    win.SetBkMode(dc, .TRANSPARENT)
    return win.LRESULT(uintptr(ui.card_brush))
}
