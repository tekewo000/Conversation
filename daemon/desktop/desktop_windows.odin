package desktop

import "base:runtime"
import "core:mem"
import win "core:sys/windows"
import "core:thread"

WINDOW_CLASS :: "Conversation.Daemon.Desktop"
APP_TITLE :: "Conversation"
WINDOW_WIDTH :: 704
WINDOW_HEIGHT :: 644
WINDOW_STYLE :: win.WS_CAPTION | win.WS_SYSMENU | win.WS_MINIMIZEBOX | win.WS_CLIPCHILDREN | win.WS_VSCROLL
HOST_TIMER :: 1
JOB_TIMER :: 2
TRAY_ID :: 1
TRAY_MESSAGE :: win.WM_APP + 1
TRAY_KEY_SELECT :: win.NIN_SELECT | 1
TRAY_NOTIFICATION_CLICK :: win.WM_USER + 5

ID_ADDRESS :: 101
ID_START :: 102
ID_LOGIN :: 103
ID_COPY :: 104
ID_REPLY_MODEL :: 110
ID_REPLY_EFFORT :: 111
ID_REPLY_FAST :: 112
ID_MEMORY_MODEL :: 120
ID_MEMORY_EFFORT :: 121
ID_MEMORY_FAST :: 122
ID_REFRESH :: 130
ID_SAVE :: 131
ID_USAGE :: 132
ID_GITHUB :: 133
ID_UPDATE_CHECK :: 141
ID_UPDATE_ACTION :: 142
ID_UPDATE_VERSION :: 143
ID_UPDATE_DETAIL :: 144
ID_SHOW :: 201
ID_EXIT :: 202
ID_TRAY_UPDATE_CHECK :: 211
ID_TRAY_UPDATE_ACTION :: 212
SYSTEM_EXIT :: 0x1f10

Tone :: enum {Normal, Success, Error}

Model_Controls :: struct {
    heading, model_label, model, effort_label, effort, fast: win.HWND,
}

Desktop :: struct {
    api: API,
    window: win.HWND,
    instance: win.HINSTANCE,
    icon: win.HICON,
    dpi: i32,
    client_width, scroll: i32,
    taskbar_created: win.UINT,
    tray_present, tray_v4, exiting: bool,
    title, subtitle, status, connection_heading, address_label, connection_note, account: win.HWND,
    address, start, login, copy_token, models_heading, usage_heading, usage_note: win.HWND,
    usage, refresh, save, notice: win.HWND,
    github_button: win.HWND,
    github: GitHub_Dialog,
    updates: Update_Controls,
    reply, memory: Model_Controls,
    body_font, heading_font, title_font: win.HFONT,
    page_brush, card_brush, edge_brush, status_brush, running_brush: win.HBRUSH,
    high_contrast: bool,
    tone: Tone,
    scratch, host_memory, settings_memory: mem.Dynamic_Arena,
    host: Host_Status,
    host_json: string,
    preferences: Preferences,
    loaded, dirty, attempted_start, attempted_preferences: bool,
    attempted_revision: string,
    worker: ^thread.Thread,
    job: Job,
}

run :: proc(api: API) {
    ui := Desktop{api = api}
    mem.dynamic_arena_init(&ui.scratch)
    mem.dynamic_arena_init(&ui.host_memory)
    mem.dynamic_arena_init(&ui.settings_memory)
    mem.dynamic_arena_init(&ui.job.memory)
    mem.dynamic_arena_init(&ui.github.people_memory)
    mem.dynamic_arena_init(&ui.github.job.memory)
    context.temp_allocator = mem.dynamic_arena_allocator(&ui.scratch)
    defer {
        if ui.api.shutdown != nil do ui.api.shutdown(ui.api.user_data)
        reset_job(&ui)
        reset_github_job(&ui.github)
        mem.dynamic_arena_destroy(&ui.github.job.memory)
        mem.dynamic_arena_destroy(&ui.github.people_memory)
        delete(ui.attempted_revision)
        delete(ui.updates.notified_available)
        delete(ui.updates.notified_ready)
        mem.dynamic_arena_destroy(&ui.job.memory)
        mem.dynamic_arena_destroy(&ui.settings_memory)
        mem.dynamic_arena_destroy(&ui.host_memory)
        mem.dynamic_arena_destroy(&ui.scratch)
    }

    win.SetProcessDpiAwarenessContext(win.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
    controls := win.INITCOMMONCONTROLSEX{dwSize = size_of(win.INITCOMMONCONTROLSEX), dwICC = win.ICC_STANDARD_CLASSES}
    win.InitCommonControlsEx(&controls)
    ui.instance = win.HINSTANCE(win.GetModuleHandleW(nil))
    ui.icon = win.LoadIconW(ui.instance, win.LPCWSTR(win.MAKEINTRESOURCEW(1)))
    if ui.icon == nil do ui.icon = win.LoadIconW(nil, win.LPCWSTR(win.MAKEINTRESOURCEW(32512)))
    ui.taskbar_created = win.RegisterWindowMessageW(wide("TaskbarCreated"))
    window_class := win.WNDCLASSEXW{
        cbSize = size_of(win.WNDCLASSEXW),
        lpfnWndProc = window_proc,
        hInstance = ui.instance,
        hIcon = ui.icon,
        hIconSm = ui.icon,
        hCursor = win.LoadCursorW(nil, win.LPCWSTR(win.MAKEINTRESOURCEW(32512))),
        lpszClassName = wide(WINDOW_CLASS),
    }
    if win.RegisterClassExW(&window_class) == 0 {
        win.MessageBoxW(nil, wide("Conversation のウィンドウを登録できませんでした。"), wide(APP_TITLE), win.MB_ICONERROR)
        return
    }
    defer win.UnregisterClassW(wide(WINDOW_CLASS), ui.instance)
    register_github_window(&ui)
    defer if ui.github.registered do win.UnregisterClassW(wide(GITHUB_WINDOW_CLASS), ui.instance)

    window := win.CreateWindowExW(0, wide(WINDOW_CLASS), wide(APP_TITLE), WINDOW_STYLE,
        win.CW_USEDEFAULT, win.CW_USEDEFAULT, WINDOW_WIDTH, WINDOW_HEIGHT, nil, nil, ui.instance, &ui)
    if window == nil {
        win.MessageBoxW(nil, wide("Conversation のウィンドウを開けませんでした。"), wide(APP_TITLE), win.MB_ICONERROR)
        return
    }
    window_menu := win.GetSystemMenu(window, false)
    if window_menu != nil {
        win.AppendMenuW(window_menu, win.MF_SEPARATOR, 0, nil)
        win.AppendMenuW(window_menu, win.MF_STRING, SYSTEM_EXIT, wide("Conversation を終了"))
    }
    create_controls(&ui)
    set_window_size(&ui, true)
    tray_icon(&ui, win.NIM_ADD)
    set_text(ui.connection_note, "Tailscale の状態を確認しています…")
    update_enabled(&ui)
    if !api.tray_only || !ui.tray_present do show_window(&ui)
    win.SetTimer(window, HOST_TIMER, 1200, nil)
    win.PostMessageW(window, win.WM_TIMER, HOST_TIMER, 0)

    message: win.MSG
    for win.GetMessageW(&message, nil, 0, 0) > 0 {
        dialog := ui.github.window if ui.github.window != nil else window
        if !win.IsWindowVisible(dialog) || !win.IsDialogMessageW(dialog, &message) {
            win.TranslateMessage(&message)
            win.DispatchMessageW(&message)
        }
        mem.dynamic_arena_free_all(&ui.scratch)
    }
    if win.IsWindow(window) do exit_window(&ui)
    delete_appearance(&ui)
}

window_proc :: proc "system" (window: win.HWND, message: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
    if message == win.WM_NCCREATE {
        create := (^win.CREATESTRUCTW)(uintptr(lparam))
        ui := (^Desktop)(create.lpCreateParams)
        ui.window = window
        ui.dpi = max(96, i32(win.GetDpiForWindow(window)))
        win.SetWindowLongPtrW(window, win.GWLP_USERDATA, win.LONG_PTR(uintptr(ui)))
        return win.DefWindowProcW(window, message, wparam, lparam)
    }
    ui := (^Desktop)(uintptr(win.GetWindowLongPtrW(window, win.GWLP_USERDATA)))
    if ui == nil do return win.DefWindowProcW(window, message, wparam, lparam)
    context = runtime.default_context()
    context.temp_allocator = mem.dynamic_arena_allocator(&ui.scratch)
    if message == ui.taskbar_created {
        ui.tray_present = false
        tray_icon(ui, win.NIM_ADD)
        return 0
    }
    switch message {
    case win.WM_COMMAND:
        handle_command(ui, win.UINT(wparam & 0xffff), win.UINT((wparam >> 16) & 0xffff))
        return 0
    case win.WM_SYSCOMMAND:
        command := wparam & 0xfff0
        if command == SYSTEM_EXIT {
            if request_close_github(ui, exit_app = true) do exit_window(ui)
            return 0
        }
        if command == win.SC_MINIMIZE && ui.tray_present {
            win.ShowWindow(window, win.SW_HIDE)
            return 0
        }
    case win.WM_CLOSE:
        win.ShowWindow(window, win.SW_HIDE if ui.tray_present else win.SW_MINIMIZE)
        return 0
    case win.WM_ENDSESSION:
        if wparam != 0 do exit_window(ui)
        return 0
    case win.WM_DESTROY:
        win.KillTimer(window, HOST_TIMER)
        win.KillTimer(window, JOB_TIMER)
        if ui.tray_present do tray_icon(ui, win.NIM_DELETE)
        win.PostQuitMessage(0)
        return 0
    case win.WM_TIMER:
        if wparam == HOST_TIMER {
            if !ui.tray_present do tray_icon(ui, win.NIM_ADD)
            refresh_host(ui)
        } else if wparam == JOB_TIMER {
            finish_job(ui)
        }
        return 0
    case TRAY_MESSAGE:
        event := win.UINT(uintptr(lparam) & 0xffff)
        switch event {
        case win.WM_LBUTTONDBLCLK, TRAY_KEY_SELECT, TRAY_NOTIFICATION_CLICK:
            show_window(ui)
        case win.WM_CONTEXTMENU:
            point := win.POINT{i32(i16(wparam & 0xffff)), i32(i16((wparam >> 16) & 0xffff))}
            show_tray_menu(ui, point)
        case win.WM_RBUTTONUP:
            if !ui.tray_v4 {
                point: win.POINT
                win.GetCursorPos(&point)
                show_tray_menu(ui, point)
            }
        }
        return 0
    case win.WM_SIZE:
        if wparam != win.SIZE_MINIMIZED && ui.title != nil do layout(ui)
        return 0
    case win.WM_DPICHANGED:
        ui.dpi = max(1, i32(wparam & 0xffff))
        if ui.title != nil {
            refresh_appearance(ui)
            suggested := (^win.RECT)(uintptr(lparam))
            position_window(ui, suggested.left, suggested.top)
        }
        return 0
    case win.WM_SETTINGCHANGE, win.WM_SYSCOLORCHANGE:
        if ui.title != nil {
            refresh_appearance(ui)
            win.InvalidateRect(window, nil, true)
        }
    case win.WM_VSCROLL:
        scroll_window(ui, win.UINT(wparam & 0xffff), 0)
        return 0
    case win.WM_MOUSEWHEEL:
        scroll_window(ui, 0, i32(i16((wparam >> 16) & 0xffff)))
        return 0
    case win.WM_PAINT:
        paint_window(ui)
        return 0
    case win.WM_ERASEBKGND:
        return 1
    case win.WM_CTLCOLORSTATIC:
        return color_label(ui, win.HDC(uintptr(wparam)), win.HWND(uintptr(lparam)))
    }
    return win.DefWindowProcW(window, message, wparam, lparam)
}

handle_command :: proc(ui: ^Desktop, id, event: win.UINT) {
    switch id {
    case ID_SHOW:
        show_window(ui)
    case ID_EXIT:
        if request_close_github(ui, exit_app = true) do exit_window(ui)
    case ID_GITHUB:
        if event == win.BN_CLICKED && win.IsWindowEnabled(ui.github_button) do open_github_window(ui)
    case ID_ADDRESS:
        if event == win.CBN_SELCHANGE {
            update_connection_note(ui)
            update_enabled(ui)
        }
    case ID_START:
        if event == win.BN_CLICKED && win.IsWindowEnabled(ui.start) {
            ui.attempted_start = true
            begin_job(ui, .Start, selected_address(ui))
        }
    case ID_LOGIN:
        if event == win.BN_CLICKED && win.IsWindowEnabled(ui.login) do begin_job(ui, .Login)
    case ID_COPY:
        if event == win.BN_CLICKED && win.IsWindowEnabled(ui.copy_token) do begin_job(ui, .Copy_Token)
    case ID_REPLY_MODEL, ID_MEMORY_MODEL:
        if event == win.CBN_SELCHANGE {
            row := ui.reply if id == ID_REPLY_MODEL else ui.memory
            configure_model(row, selected_model(ui, row.model), "", false)
            preferences_changed(ui)
        }
    case ID_REPLY_EFFORT, ID_MEMORY_EFFORT:
        if event == win.CBN_SELCHANGE do preferences_changed(ui)
    case ID_REPLY_FAST, ID_MEMORY_FAST:
        if event == win.BN_CLICKED do preferences_changed(ui)
    case ID_REFRESH:
        if event == win.BN_CLICKED && win.IsWindowEnabled(ui.refresh) {
            if ui.dirty && win.MessageBoxW(ui.window, wide("未保存の変更を破棄して、最新の設定を読み込みますか？"),
                wide(APP_TITLE), win.MB_ICONQUESTION | win.MB_YESNO | win.MB_DEFBUTTON2) != win.IDYES {
                return
            }
            begin_job(ui, .Refresh)
        }
    case ID_SAVE:
        if event == win.BN_CLICKED && win.IsWindowEnabled(ui.save) do save_preferences(ui)
    case ID_USAGE:
        if event == win.BN_CLICKED && win.IsWindowEnabled(ui.usage) {
            result := win.ShellExecuteW(ui.window, wide("open"), wide(USAGE_URL), nil, nil, win.SW_SHOWNORMAL)
            if uintptr(result) <= 32 do feedback(ui, "ブラウザーを開けませんでした。", .Error)
        }
    case ID_UPDATE_CHECK, ID_TRAY_UPDATE_CHECK:
        if event == win.BN_CLICKED do request_update(ui, false)
    case ID_UPDATE_ACTION, ID_TRAY_UPDATE_ACTION:
        if event == win.BN_CLICKED do request_update(ui, true)
    }
}

show_window :: proc(ui: ^Desktop) {
    if ui.exiting do return
    if ui.github.window != nil {
        win.SetForegroundWindow(ui.github.window)
        return
    }
    win.ShowWindow(ui.window, win.SW_RESTORE)
    win.SetForegroundWindow(ui.window)
    if win.GetFocus() == ui.window {
        for control in ([]win.HWND{ui.login, ui.address, ui.start, ui.copy_token, ui.reply.model, ui.refresh}) {
            if win.IsWindowEnabled(control) {
                win.SetFocus(control)
                break
            }
        }
    }
}

exit_window :: proc(ui: ^Desktop) {
    if ui.exiting do return
    ui.exiting = true
    destroy_github_window(ui)
    win.DestroyWindow(ui.window)
}

tray_icon :: proc(ui: ^Desktop, command: win.DWORD) {
    data := win.NOTIFYICONDATAW{
        cbSize = size_of(win.NOTIFYICONDATAW),
        hWnd = ui.window,
        uID = TRAY_ID,
        uFlags = win.NIF_MESSAGE | win.NIF_ICON | win.NIF_TIP | win.NIF_SHOWTIP,
        uCallbackMessage = TRAY_MESSAGE,
        hIcon = ui.icon,
    }
    tip := "Conversation · 稼働中" if ui.host.running else "Conversation · PC ホスト"
    if update_ready(ui.host) {
        tip = "Conversation · 更新の準備完了"
    } else if ui.host.installed && ui.host.update_state == "available" {
        tip = "Conversation · 新しいバージョンがあります"
    }
    _ = win.utf8_to_wstring(data.szTip[:], tip)
    switch command {
    case win.NIM_ADD:
        ui.tray_present = bool(win.Shell_NotifyIconW(command, &data))
        if ui.tray_present {
            data.uVersion = 4
            ui.tray_v4 = bool(win.Shell_NotifyIconW(win.NIM_SETVERSION, &data))
        }
    case win.NIM_DELETE:
        _ = win.Shell_NotifyIconW(command, &data)
        ui.tray_present = false
    case:
        _ = win.Shell_NotifyIconW(command, &data)
    }
}

show_tray_menu :: proc(ui: ^Desktop, point: win.POINT) {
    if ui.exiting do return
    menu := win.CreatePopupMenu()
    if menu == nil do return
    defer win.DestroyMenu(menu)
    win.AppendMenuW(menu, win.MF_STRING, ID_SHOW, wide("Conversation を開く"))
    win.SetMenuDefaultItem(menu, ID_SHOW, 0)
    win.AppendMenuW(menu, win.MF_SEPARATOR, 0, nil)
    append_update_menu(ui, menu)
    win.AppendMenuW(menu, win.MF_STRING, ID_EXIT, wide("終了"))
    win.SetForegroundWindow(ui.window)
    command := win.TrackPopupMenu(menu, win.TPM_RETURNCMD | win.TPM_RIGHTBUTTON | win.TPM_NONOTIFY,
        point.x, point.y, 0, ui.window, nil)
    win.PostMessageW(ui.window, win.WM_NULL, 0, 0)
    if command != 0 do handle_command(ui, win.UINT(command), 0)
}

wide :: proc(text: string) -> win.LPCWSTR {
    return win.utf8_to_wstring(text) if text != "" else win.LPCWSTR(nil)
}

set_text :: proc(control: win.HWND, text: string) {
    win.SetWindowTextW(control, wide(text))
}

combo_reset :: proc(control: win.HWND) { win.SendMessageW(control, win.CB_RESETCONTENT, 0, 0) }
combo_add :: proc(control: win.HWND, text: string) {
    win.SendMessageW(control, win.CB_ADDSTRING, 0, transmute(win.LPARAM)wide(text))
}
combo_select :: proc(control: win.HWND, index: int) {
    win.SendMessageW(control, win.CB_SETCURSEL, win.WPARAM(index), 0)
}
combo_index :: proc(control: win.HWND) -> int {
    return int(win.SendMessageW(control, win.CB_GETCURSEL, 0, 0))
}

checked :: proc(button: win.HWND) -> bool {
    return win.SendMessageW(button, win.BM_GETCHECK, 0, 0) == win.BST_CHECKED
}
set_checked :: proc(button: win.HWND, check: bool) {
    win.SendMessageW(button, win.BM_SETCHECK, win.BST_CHECKED if check else win.BST_UNCHECKED, 0)
}

copy_to_clipboard :: proc(window: win.HWND, text: string) -> bool {
    encoded := win.utf8_to_utf16(text)
    if encoded == nil || !win.OpenClipboard(window) do return false
    defer win.CloseClipboard()
    bytes := (len(encoded) + 1) * size_of(u16)
    data := win.GlobalAlloc(win.GHND, win.SIZE_T(bytes))
    if data == nil do return false
    buffer := ([^]u16)(win.GlobalLock(win.HGLOBAL(data)))
    if buffer != nil {
        copy(buffer[:len(encoded)], encoded)
        win.GlobalUnlock(win.HGLOBAL(data))
        if win.EmptyClipboard() && win.SetClipboardData(win.CF_UNICODETEXT, win.HANDLE(data)) != nil do return true
    }
    win.GlobalFree(data)
    return false
}
