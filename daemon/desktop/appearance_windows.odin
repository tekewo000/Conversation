package desktop

import win "core:sys/windows"

Color_White :: win.COLORREF(0xffffff)
Color_Page :: win.COLORREF(0xf7f5f8)
Color_Text :: win.COLORREF(0x2c2029)
Color_Note :: win.COLORREF(0x635661)
Color_Edge :: win.COLORREF(0xe8e2e9)
Color_Status :: win.COLORREF(0xefe6f4)
Color_Running_BG :: win.COLORREF(0xe8f2e4)
Color_Running_Text :: win.COLORREF(0x385830)
Color_Error :: win.COLORREF(0x373194)

create_controls :: proc(ui: ^Desktop) {
    ui.title = label(ui, "Conversation")
    ui.subtitle = label(ui, "PC ホスト")
    ui.status = control(ui, "STATIC", "待機中", win.SS_CENTER | win.SS_CENTERIMAGE | win.SS_ENDELLIPSIS, 0)
    ui.connection_heading = label(ui, "スマホとの接続")
    ui.github_button = button(ui, "GitHub バックアップ", ID_GITHUB)
    ui.address_label = label(ui, "接続先 IPv4")
    ui.address = combo(ui, ID_ADDRESS)
    ui.start = button(ui, "ホストを起動", ID_START)
    ui.copy_token = button(ui, "端末トークンをコピー", ID_COPY)
    ui.connection_note = label(ui, "")
    ui.account = label(ui, "ChatGPT にログインするとモデル設定を利用できます。")
    ui.login = button(ui, "ChatGPT にログイン", ID_LOGIN)
    ui.models_heading = label(ui, "モデル設定")
    ui.reply = make_model_controls(ui, "返信", ID_REPLY_MODEL, ID_REPLY_EFFORT, ID_REPLY_FAST)
    ui.memory = make_model_controls(ui, "記憶の整理", ID_MEMORY_MODEL, ID_MEMORY_EFFORT, ID_MEMORY_FAST)
    ui.usage_heading = label(ui, "利用状況")
    ui.usage_note = label(ui, "ChatGPT でプランの使用量を確認できます。")
    ui.usage = button(ui, "ChatGPT で確認", ID_USAGE)
    ui.updates.heading = label(ui, "アプリの更新")
    ui.updates.version = control(ui, "STATIC", "", win.SS_LEFT | win.SS_CENTERIMAGE | win.SS_NOPREFIX | win.SS_ENDELLIPSIS, ID_UPDATE_VERSION)
    ui.updates.detail = control(ui, "STATIC", "", win.SS_LEFT | win.SS_NOPREFIX | win.SS_ENDELLIPSIS, ID_UPDATE_DETAIL)
    ui.updates.check = button(ui, "更新を確認", ID_UPDATE_CHECK)
    ui.updates.action = button(ui, "更新して再起動", ID_UPDATE_ACTION)
    ui.notice = control(ui, "STATIC", "", win.SS_LEFT | win.SS_NOPREFIX, 0)
    ui.refresh = button(ui, "再読み込み", ID_REFRESH)
    ui.save = button(ui, "保存", ID_SAVE, win.BS_DEFPUSHBUTTON)
    refresh_appearance(ui)
}

make_model_controls :: proc(ui: ^Desktop, heading: string, model_id, effort_id, fast_id: int) -> Model_Controls {
    return Model_Controls{
        heading = label(ui, heading),
        model_label = label(ui, "モデル"),
        model = combo(ui, model_id),
        effort_label = label(ui, "推論強度"),
        effort = combo(ui, effort_id),
        fast = button(ui, "Fast", fast_id, win.BS_AUTOCHECKBOX),
    }
}

label :: proc(ui: ^Desktop, text: string) -> win.HWND {
    return control(ui, "STATIC", text, win.SS_LEFT | win.SS_CENTERIMAGE | win.SS_NOPREFIX | win.SS_ENDELLIPSIS, 0)
}

button :: proc(ui: ^Desktop, text: string, id: int, kind: win.DWORD = win.BS_PUSHBUTTON) -> win.HWND {
    return control(ui, "BUTTON", text, win.WS_TABSTOP | kind, id)
}

combo :: proc(ui: ^Desktop, id: int) -> win.HWND {
    return control(ui, "COMBOBOX", "", win.WS_TABSTOP | win.WS_VSCROLL | win.CBS_DROPDOWNLIST | win.CBS_HASSTRINGS, id)
}

control :: proc(ui: ^Desktop, class, text: string, style: win.DWORD, id: int) -> win.HWND {
    return win.CreateWindowExW(0, wide(class), wide(text), win.WS_CHILD | win.WS_VISIBLE | style,
        0, 0, 0, 0, ui.window, win.HMENU(uintptr(id)), ui.instance, nil)
}

scale :: proc(ui: ^Desktop, value: i32) -> i32 { return (value * ui.dpi + 48) / 96 }

layout :: proc(ui: ^Desktop) {
    bounds: win.RECT
    win.GetClientRect(ui.window, &bounds)
    ui.client_width = max(448, bounds.right * 96 / ui.dpi)
    update_extra := update_layout_extra(ui)
    content_height := scale(ui, WINDOW_HEIGHT + update_extra)
    ui.scroll = clamp(ui.scroll, 0, max(0, content_height - bounds.bottom))
    info := win.SCROLLINFO{cbSize = size_of(win.SCROLLINFO), fMask = win.SIF_RANGE | win.SIF_PAGE | win.SIF_POS,
        nMin = 0, nMax = content_height - 1, nPage = win.UINT(max(0, bounds.bottom)), nPos = ui.scroll}
    win.SetScrollInfo(ui.window, win.SB_VERT, &info, true)

    right := ui.client_width - 44
    place(ui, ui.title, 30, 19, right - 183, 38)
    place(ui, ui.subtitle, 32, 57, right - 183, 20)
    place(ui, ui.status, right - 128, 32, 128, 30)

    place(ui, ui.connection_heading, 44, 98, right - 206, 25)
    place(ui, ui.github_button, right - 148, 96, 148, 30)
    place(ui, ui.address_label, 44, 126, right - 44, 20)
    place(ui, ui.address, 44, 152, right - 326, 235)
    place(ui, ui.start, right - 274, 148, 117, 32)
    place(ui, ui.copy_token, right - 148, 148, 148, 32)
    place(ui, ui.connection_note, 44, 181, right - 44, 20)
    place(ui, ui.account, 44, 205, right - 200, 22)
    place(ui, ui.login, right - 148, 200, 148, 32)

    middle := ui.client_width / 2
    place(ui, ui.models_heading, 44, 256, right - 44, 25)
    layout_model(ui, ui.reply, 44, middle - 64)
    layout_model(ui, ui.memory, middle + 16, right - middle - 16)

    place(ui, ui.usage_heading, 44, 446, right - 205, 23)
    place(ui, ui.usage_note, 44, 470, right - 205, 18)
    place(ui, ui.usage, right - 148, 452, 148, 32)

    layout_updates(ui, right, update_extra)
    place(ui, ui.notice, 30, 600 + update_extra, right - 245, 36)
    place(ui, ui.refresh, right - 190, 599 + update_extra, 110, 32)
    place(ui, ui.save, right - 70, 599 + update_extra, 70, 32)
    win.RedrawWindow(ui.window, nil, nil, win.RedrawWindowFlags(win.UINT(win.RedrawWindowFlags.RDW_INVALIDATE) |
        win.UINT(win.RedrawWindowFlags.RDW_ALLCHILDREN)))
}

update_layout_extra :: proc(ui: ^Desktop) -> i32 {
    return 44 if ui.client_width < 580 else 0
}

layout_updates :: proc(ui: ^Desktop, right, extra: i32) {
    // Small work areas put the update actions on their own row.
    text_right := right if extra > 0 else right - 265
    button_top: i32 = 581 if extra > 0 else 528
    place(ui, ui.updates.heading, 44, 516, 104, 24)
    place(ui, ui.updates.version, 152, 517, text_right - 152, 22)
    place(ui, ui.updates.detail, 44, 544, text_right - 44, 36)
    place(ui, ui.updates.check, right - 255, button_top, 106, 32)
    place(ui, ui.updates.action, right - 139, button_top, 139, 32)
}

layout_model :: proc(ui: ^Desktop, row: Model_Controls, x, width: i32) {
    place(ui, row.heading, x, 287, width, 22)
    place(ui, row.model_label, x, 319, 69, 21)
    place(ui, row.model, x + 71, 316, width - 71, 236)
    place(ui, row.effort_label, x, 353, 69, 21)
    place(ui, row.effort, x + 71, 350, width - 71, 208)
    place(ui, row.fast, x + 71, 385, width - 71, 25)
}

place :: proc(ui: ^Desktop, handle: win.HWND, x, y, width, height: i32) {
    win.MoveWindow(handle, scale(ui, x), scale(ui, y) - ui.scroll, scale(ui, max(width, 36)), scale(ui, height), false)
}

set_window_size :: proc(ui: ^Desktop, center: bool) {
    at: win.RECT
    win.GetWindowRect(ui.window, &at)
    position_window(ui, at.left, at.top, center)
}

position_window :: proc(ui: ^Desktop, left, top: i32, center := false) {
    x, y := left, top
    bounds := win.RECT{right = scale(ui, WINDOW_WIDTH), bottom = scale(ui, WINDOW_HEIGHT)}
    win.AdjustWindowRectExForDpi(&bounds, WINDOW_STYLE & ~win.WS_VSCROLL, false, 0, win.UINT(ui.dpi))
    width, height := bounds.right - bounds.left, bounds.bottom - bounds.top
    source := win.RECT{left = x, top = y, right = x + width, bottom = y + height}
    monitor := win.MonitorFromRect(&source, .MONITOR_DEFAULTTONEAREST)
    if center do monitor = win.MonitorFromWindow(ui.window, .MONITOR_DEFAULTTONEAREST)
    info := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
    if win.GetMonitorInfoW(monitor, &info) {
        work := info.rcWork
        width = min(width, work.right - work.left)
        height = min(height, work.bottom - work.top)
        if center {
            x = work.left + (work.right - work.left - width) / 2
            y = work.top + (work.bottom - work.top - height) / 2
        } else {
            x = clamp(x, work.left, work.right - width)
            y = clamp(y, work.top, work.bottom - height)
        }
    }
    win.SetWindowPos(ui.window, nil, x, y, width, height, win.SWP_NOACTIVATE | win.SWP_NOZORDER)
    layout(ui)
}

scroll_window :: proc(ui: ^Desktop, command: win.UINT, wheel_delta: i32) {
    info := win.SCROLLINFO{cbSize = size_of(win.SCROLLINFO), fMask = win.SIF_ALL}
    if !win.GetScrollInfo(ui.window, win.SB_VERT, &info) do return
    next := ui.scroll
    if wheel_delta != 0 {
        next -= scale(ui, 46) * wheel_delta / 120
    } else {
        switch command {
        case win.SB_LINEUP: next -= scale(ui, 28)
        case win.SB_LINEDOWN: next += scale(ui, 28)
        case win.SB_PAGEUP: next -= i32(info.nPage)
        case win.SB_PAGEDOWN: next += i32(info.nPage)
        case win.SB_THUMBPOSITION, win.SB_THUMBTRACK: next = info.nTrackPos
        case win.SB_TOP: next = 0
        case win.SB_BOTTOM: next = info.nMax
        }
    }
    next = clamp(next, 0, max(0, info.nMax - i32(info.nPage) + 1))
    if next != ui.scroll {
        ui.scroll = next
        layout(ui)
    }
}

refresh_appearance :: proc(ui: ^Desktop) {
    old_fonts := [3]win.HFONT{ui.body_font, ui.heading_font, ui.title_font}
    ui.body_font = make_font(ui, 14, 400)
    ui.heading_font = make_font(ui, 15, 650)
    ui.title_font = make_font(ui, 31, 650)

    for handle in ([]win.HWND{
        ui.subtitle, ui.status, ui.address_label, ui.address, ui.start, ui.copy_token, ui.connection_note, ui.account,
        ui.login, ui.usage_note, ui.usage, ui.notice, ui.refresh, ui.save, ui.github_button,
        ui.updates.version, ui.updates.detail, ui.updates.check, ui.updates.action,
        ui.reply.model_label, ui.reply.model, ui.reply.effort_label, ui.reply.effort, ui.reply.fast,
        ui.memory.model_label, ui.memory.model, ui.memory.effort_label, ui.memory.effort, ui.memory.fast,
    }) {
        set_font(handle, ui.body_font)
    }
    for handle in ([]win.HWND{ui.connection_heading, ui.models_heading, ui.usage_heading, ui.updates.heading, ui.reply.heading, ui.memory.heading}) {
        set_font(handle, ui.heading_font)
    }
    set_font(ui.title, ui.title_font)
    for font in old_fonts {
        if font != nil do win.DeleteObject(win.HGDIOBJ(font))
    }
    for handle in ([]win.HWND{ui.address, ui.reply.model, ui.reply.effort, ui.memory.model, ui.memory.effort}) {
        win.SendMessageW(handle, win.CB_SETITEMHEIGHT, win.WPARAM(max(uintptr)), win.LPARAM(scale(ui, 22)))
        win.SendMessageW(handle, win.CB_SETITEMHEIGHT, 0, win.LPARAM(scale(ui, 24)))
    }

    Contrast :: struct {size, flags: win.UINT, scheme: win.LPWSTR}
    contrast := Contrast{size = size_of(Contrast)}
    ui.high_contrast = bool(win.SystemParametersInfoW(win.SPI_GETHIGHCONTRAST, size_of(Contrast), &contrast, 0)) && contrast.flags & 1 != 0
    delete_brushes(ui)
    bg := win.GetSysColor(win.COLOR_WINDOW) if ui.high_contrast else Color_Page
    card := win.GetSysColor(win.COLOR_WINDOW) if ui.high_contrast else Color_White
    edges := win.GetSysColor(win.COLOR_WINDOWTEXT) if ui.high_contrast else Color_Edge
    ui.page_brush = win.CreateSolidBrush(bg)
    ui.card_brush = win.CreateSolidBrush(card)
    ui.edge_brush = win.CreateSolidBrush(edges)
    ui.status_brush = win.CreateSolidBrush(card if ui.high_contrast else Color_Status)
    ui.running_brush = win.CreateSolidBrush(card if ui.high_contrast else Color_Running_BG)
}

make_font :: proc(ui: ^Desktop, size, weight: i32) -> win.HFONT {
    return make_system_font(ui.dpi, size, weight)
}

make_system_font :: proc(dpi, size, weight: i32) -> win.HFONT {
    metrics := win.NONCLIENTMETRICSW{cbSize = size_of(win.NONCLIENTMETRICSW)}
    win.SystemParametersInfoW(win.SPI_GETNONCLIENTMETRICS, metrics.cbSize, &metrics, 0)
    font := metrics.lfMessageFont
    font.lfHeight = -(size * dpi + 48) / 96
    font.lfWeight = weight
    return win.CreateFontIndirectW(&font)
}

set_font :: proc(control: win.HWND, font: win.HFONT) {
    win.SendMessageW(control, win.WM_SETFONT, win.WPARAM(uintptr(font)), 1)
}

delete_appearance :: proc(ui: ^Desktop) {
    for font in ([]win.HFONT{ui.body_font, ui.heading_font, ui.title_font}) {
        if font != nil do win.DeleteObject(win.HGDIOBJ(font))
    }
    delete_brushes(ui)
}

delete_brushes :: proc(ui: ^Desktop) {
    for brush in ([]win.HBRUSH{ui.page_brush, ui.card_brush, ui.edge_brush, ui.status_brush, ui.running_brush}) {
        if brush != nil do win.DeleteObject(win.HGDIOBJ(brush))
    }
}

paint_window :: proc(ui: ^Desktop) {
    state: win.PAINTSTRUCT
    dc := win.BeginPaint(ui.window, &state)
    defer win.EndPaint(ui.window, &state)
    if ui.page_brush == nil do return
    win.FillRect(dc, &state.rcPaint, ui.page_brush)
    fill_card(ui, dc, 88, 238)
    fill_card(ui, dc, 248, 426)
    fill_card(ui, dc, 436, 497)
    fill_card(ui, dc, 507, 585 + update_layout_extra(ui))
    paint_rect(ui, dc, ui.client_width / 2 - 1, 287, ui.client_width / 2, 409, ui.edge_brush)
    paint_rect(ui, dc, ui.client_width - 172, 32, ui.client_width - 44, 62,
        ui.running_brush if ui.host.running else ui.status_brush)
}

fill_card :: proc(ui: ^Desktop, dc: win.HDC, top, bottom: i32) {
    paint_rect(ui, dc, 24, top, ui.client_width - 24, bottom, ui.edge_brush)
    paint_rect(ui, dc, 25, top + 1, ui.client_width - 25, bottom - 1, ui.card_brush)
}

paint_rect :: proc(ui: ^Desktop, dc: win.HDC, left, top, right, bottom: i32, brush: win.HBRUSH) {
    rect := win.RECT{scale(ui, left), scale(ui, top) - ui.scroll, scale(ui, right), scale(ui, bottom) - ui.scroll}
    win.FillRect(dc, &rect, brush)
}

color_label :: proc(ui: ^Desktop, dc: win.HDC, handle: win.HWND) -> win.LRESULT {
    if ui.page_brush == nil do return 0
    color := Color_Text
    brush := ui.card_brush
    if handle == ui.title || handle == ui.subtitle || handle == ui.notice do brush = ui.page_brush
    if handle == ui.subtitle || handle == ui.connection_note || handle == ui.usage_note || handle == ui.account ||
       handle == ui.updates.version || handle == ui.updates.detail {
        color = Color_Note
    }
    if handle == ui.status {
        brush = ui.running_brush if ui.host.running else ui.status_brush
        if ui.host.running do color = Color_Running_Text
    }
    if handle == ui.notice {
        switch ui.tone {
        case .Normal: color = Color_Note
        case .Success: color = Color_Running_Text
        case .Error: color = Color_Error
        }
    }
    if handle == ui.updates.detail {
        if ui.host.update_state == "error" do color = Color_Error
        if update_ready(ui.host) do color = Color_Running_Text
    }
    if ui.high_contrast do color = win.GetSysColor(win.COLOR_WINDOWTEXT)
    win.SetTextColor(dc, color)
    win.SetBkMode(dc, .TRANSPARENT)
    return win.LRESULT(uintptr(brush))
}

feedback :: proc(ui: ^Desktop, message: string, tone: Tone = .Normal) {
    ui.tone = tone
    set_text(ui.notice, message)
    win.InvalidateRect(ui.notice, nil, true)
}
