#+build windows
package updater

import "core:strings"
import win "core:sys/windows"
import "core:time"

foreign import winhttp "system:Winhttp.lib"

@(private)
Http_Handle :: distinct rawptr

@(default_calling_convention="system", private)
foreign winhttp {
    WinHttpOpen :: proc(agent: win.LPCWSTR, access: u32, proxy, bypass: win.LPCWSTR, flags: u32) -> Http_Handle ---
    WinHttpConnect :: proc(session: Http_Handle, server: win.LPCWSTR, port: u16, reserved: u32) -> Http_Handle ---
    WinHttpOpenRequest :: proc(connection: Http_Handle, method, path, version, referrer: win.LPCWSTR, accepts: ^win.LPCWSTR, flags: u32) -> Http_Handle ---
    WinHttpSetTimeouts :: proc(handle: Http_Handle, resolve, connect, send, receive: i32) -> win.BOOL ---
    WinHttpSetOption :: proc(handle: Http_Handle, option: u32, value: rawptr, size: u32) -> win.BOOL ---
    WinHttpSendRequest :: proc(request: Http_Handle, headers: win.LPCWSTR, header_length: u32, body: rawptr, body_length, total_length: u32, user: uintptr) -> win.BOOL ---
    WinHttpReceiveResponse :: proc(request: Http_Handle, reserved: rawptr) -> win.BOOL ---
    WinHttpQueryHeaders :: proc(request: Http_Handle, query: u32, name: win.LPCWSTR, buffer: rawptr, size, index: ^u32) -> win.BOOL ---
    WinHttpReadData :: proc(request: Http_Handle, buffer: rawptr, size: u32, received: ^u32) -> win.BOOL ---
    WinHttpCloseHandle :: proc(handle: Http_Handle) -> win.BOOL ---
}

Cancel :: #type proc(data: rawptr) -> bool

@(private)
Operation :: struct {
    cancel: Cancel,
    data: rawptr,
    started: time.Tick,
    timeout: time.Duration,
}

@(private)
operation_error :: proc(op: Operation) -> string {
    if op.cancel != nil && op.cancel(op.data) do return "Windows update cancelled."
    if time.tick_since(op.started) >= op.timeout do return "Windows update timed out."
    return ""
}

@(private)
Http_Exchange :: struct {
    session, connection, request: Http_Handle,
    status: u32,
}

@(private)
close_http :: proc(http: Http_Exchange) {
    if http.request != nil do WinHttpCloseHandle(http.request)
    if http.connection != nil do WinHttpCloseHandle(http.connection)
    if http.session != nil do WinHttpCloseHandle(http.session)
}

@(private)
update_url :: proc(url: string, api: bool, first: bool) -> (host, path: string, ok: bool) {
    if len(url) > 4096 || !strings.has_prefix(url, "https://") do return
    for octet in transmute([]byte)url {
        if octet <= ' ' || octet >= 127 || octet == '\\' || octet == '#' do return
    }
    address := url[len("https://"):]
    path_at := strings.index_byte(address, '/')
    if path_at <= 0 do return
    host, path = address[:path_at], address[path_at:]
    if api do return host, path, host == "api.github.com" && strings.has_prefix(path, API_PATH)
    if host == "github.com" do return host, path, strings.has_prefix(path, DOWNLOAD_PATH)
    return host, path, !first && (host == "release-assets.githubusercontent.com" || host == "objects.githubusercontent.com")
}

@(private)
open_http :: proc(host, path: string, api: bool) -> (http: Http_Exchange, ok: bool) {
    defer if !ok do close_http(http)
    AUTOMATIC_PROXY :: u32(4)
    SECURE :: u32(0x00800000)
    DISABLE_FEATURE :: u32(63)
    DISABLE_COOKIES_REDIRECTS_AUTH :: u32(1 | 2 | 4)
    QUERY_STATUS_CODE_NUMBER :: u32(19 | 0x20000000)
    http.session = WinHttpOpen(win.utf8_to_wstring("Conversation-PC-Updater/1"), AUTOMATIC_PROXY, nil, nil, 0)
    if http.session == nil || !WinHttpSetTimeouts(http.session, 4000, 4000, 6000, 6000) do return
    http.connection = WinHttpConnect(http.session, win.utf8_to_wstring(host), 443, 0)
    if http.connection == nil do return
    http.request = WinHttpOpenRequest(http.connection, win.utf8_to_wstring("GET"), win.utf8_to_wstring(path), nil, nil, nil, SECURE)
    if http.request == nil do return
    disabled := DISABLE_COOKIES_REDIRECTS_AUTH
    if !WinHttpSetOption(http.request, DISABLE_FEATURE, &disabled, size_of(disabled)) do return
    headers := "Accept: application/vnd.github+json\r\nX-GitHub-Api-Version: 2022-11-28\r\n" if api else "Accept: application/octet-stream\r\n"
    if !WinHttpSendRequest(http.request, win.utf8_to_wstring(headers), max(u32), nil, 0, 0, 0) ||
       !WinHttpReceiveResponse(http.request, nil) {
        return
    }
    size := u32(size_of(http.status))
    ok = bool(WinHttpQueryHeaders(http.request, QUERY_STATUS_CODE_NUMBER, nil, &http.status, &size, nil))
    return
}

@(private)
open_remote :: proc(url: string, api: bool, op: Operation) -> (Http_Exchange, string) {
    address := url
    for redirect in 0..<5 {
        if err := operation_error(op); err != "" do return {}, err
        host, path, safe := update_url(address, api, redirect == 0)
        if !safe do return {}, "Windows update rejected an unexpected download address."
        http, opened := open_http(host, path, api)
        if !opened {
            if err := operation_error(op); err != "" do return {}, err
            return {}, "Could not connect to GitHub for the Windows update."
        }
        if http.status == 200 do return http, ""
        if !api && (http.status == 301 || http.status == 302 || http.status == 303 || http.status == 307 || http.status == 308) {
            location: [4097]u16
            size := u32(size_of(location))
            found := WinHttpQueryHeaders(http.request, 33, nil, &location, &size, nil)
            close_http(http)
            if !found || size == 0 || size%2 != 0 || size >= size_of(location) {
                return {}, "Windows update received an invalid GitHub redirect."
            }
            converted, convert_err := win.wstring_to_utf8(cstring16(raw_data(location[:])), allocator=context.temp_allocator)
            if convert_err != nil do return {}, "Windows update received an invalid GitHub redirect."
            address = converted
            continue
        }
        close_http(http)
        if api && (http.status == 403 || http.status == 429) do return {}, "GitHub update checks are temporarily limited. Try again later."
        return {}, "GitHub could not provide the Windows update files."
    }
    return {}, "Windows update received too many GitHub redirects."
}

@(private)
read_http :: proc(http: Http_Exchange, buffer: []byte, op: Operation) -> (int, string) {
    if err := operation_error(op); err != "" do return 0, err
    count: u32
    read := WinHttpReadData(http.request, raw_data(buffer), u32(len(buffer)), &count)
    if err := operation_error(op); err != "" do return 0, err
    return int(count), "" if read else "The Windows update download was interrupted."
}

@(private)
read_remote :: proc(url: string, api: bool, limit: int, op: Operation) -> ([]byte, string) {
    http, err := open_remote(url, api, op)
    if err != "" do return nil, err
    defer close_http(http)
    content := make([dynamic]byte, 0, min(4096, limit), context.temp_allocator)
    buffer: [8192]byte
    for {
        count, read_err := read_http(http, buffer[:], op)
        if read_err != "" do return nil, read_err
        if count == 0 do return content[:], ""
        if len(content) + count > limit do return nil, "Windows update metadata is too large."
        append(&content, ..buffer[:count])
    }
}
