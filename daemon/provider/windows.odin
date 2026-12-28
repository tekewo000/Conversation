#+build windows
package provider

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import win "core:sys/windows"
import "core:time"

foreign import winhttp "system:Winhttp.lib"
foreign import crypt32 "system:Crypt32.lib"

Http_Handle :: distinct rawptr
Data_Blob :: struct {
    size: u32,
    pointer: [^]byte,
}

@(default_calling_convention="system")
foreign winhttp {
    WinHttpOpen :: proc(agent: win.LPCWSTR, access: u32, proxy, bypass: win.LPCWSTR, flags: u32) -> Http_Handle ---
    WinHttpConnect :: proc(session: Http_Handle, server: win.LPCWSTR, port: u16, reserved: u32) -> Http_Handle ---
    WinHttpOpenRequest :: proc(connection: Http_Handle, method, path, version, referrer: win.LPCWSTR, accepts: ^win.LPCWSTR, flags: u32) -> Http_Handle ---
    WinHttpSetTimeouts :: proc(handle: Http_Handle, resolve, connect, send, receive: i32) -> win.BOOL ---
    WinHttpSetOption :: proc(request: Http_Handle, option: u32, value: rawptr, size: u32) -> win.BOOL ---
    WinHttpSendRequest :: proc(request: Http_Handle, headers: win.LPCWSTR, header_length: u32, body: rawptr, body_length, total_length: u32, user: uintptr) -> win.BOOL ---
    WinHttpReceiveResponse :: proc(request: Http_Handle, reserved: rawptr) -> win.BOOL ---
    WinHttpQueryHeaders :: proc(request: Http_Handle, info: u32, name: win.LPCWSTR, buffer: rawptr, size, index: ^u32) -> win.BOOL ---
    WinHttpQueryDataAvailable :: proc(request: Http_Handle, available: ^u32) -> win.BOOL ---
    WinHttpReadData :: proc(request: Http_Handle, buffer: rawptr, size: u32, received: ^u32) -> win.BOOL ---
    WinHttpCloseHandle :: proc(handle: Http_Handle) -> win.BOOL ---
}

@(default_calling_convention="system")
foreign crypt32 {
    CryptProtectData :: proc(data: ^Data_Blob, description: win.LPCWSTR, entropy: ^Data_Blob, reserved, prompt: rawptr, flags: u32, output: ^Data_Blob) -> win.BOOL ---
    CryptUnprotectData :: proc(data: ^Data_Blob, description: ^win.LPWSTR, entropy: ^Data_Blob, reserved, prompt: rawptr, flags: u32, output: ^Data_Blob) -> win.BOOL ---
}

// Uses the current Windows user's DPAPI profile. The caller owns the returned bytes.
protect_data :: proc(data: []byte, allocator := context.allocator) -> ([]byte, bool) {
    return dpapi(data, true, allocator)
}

unprotect_data :: proc(data: []byte, allocator := context.allocator) -> ([]byte, bool) {
    return dpapi(data, false, allocator)
}

@(private)
dpapi :: proc(data: []byte, encrypt: bool, allocator: mem.Allocator) -> ([]byte, bool) {
    if len(data) == 0 || len(data) > int(max(u32)) do return nil, false
    input := Data_Blob{u32(len(data)), raw_data(data)}
    output: Data_Blob
    UI_FORBIDDEN :: 1
    ok := CryptProtectData(&input, nil, nil, nil, nil, UI_FORBIDDEN, &output) if encrypt else
          CryptUnprotectData(&input, nil, nil, nil, nil, UI_FORBIDDEN, &output)
    if !ok do return nil, false
    defer win.LocalFree(rawptr(output.pointer))
    defer if !encrypt { for &octet in output.pointer[:int(output.size)] do octet = 0 }
    result, err := make([]byte, int(output.size), allocator)
    if err != nil do return nil, false
    copy(result, output.pointer[:int(output.size)])
    return result, true
}

@(private)
Http_Exchange :: struct {
    session, connection, request: Http_Handle,
    status: u32,
    started: time.Tick,
}

@(private)
close_http :: proc(exchange: Http_Exchange) {
    if exchange.request != nil do WinHttpCloseHandle(exchange.request)
    if exchange.connection != nil do WinHttpCloseHandle(exchange.connection)
    if exchange.session != nil do WinHttpCloseHandle(exchange.session)
}

@(private)
open_http :: proc(host, path, method, headers: string, body: []byte) -> (http: Http_Exchange, ok: bool) {
    defer if !ok { close_http(http) }
    WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY :: 4
    WINHTTP_FLAG_SECURE :: 0x00800000
    WINHTTP_OPTION_DISABLE_FEATURE :: 63
    WINHTTP_DISABLE_COOKIES :: u32(1)
    WINHTTP_DISABLE_REDIRECTS :: u32(2)
    WINHTTP_DISABLE_AUTHENTICATION :: u32(4)
    WINHTTP_QUERY_STATUS_CODE_NUMBER :: u32(19 | 0x20000000)

    http.started = time.tick_now()
    http.session = WinHttpOpen(win.utf8_to_wstring("Conversation-PC/0.1"), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
    if http.session == nil do return
    if !WinHttpSetTimeouts(http.session, 15000, 15000, 30000, 30000) do return
    http.connection = WinHttpConnect(http.session, win.utf8_to_wstring(host), 443, 0)
    if http.connection == nil do return
    http.request = WinHttpOpenRequest(http.connection, win.utf8_to_wstring(method), win.utf8_to_wstring(path), nil, nil, nil, WINHTTP_FLAG_SECURE)
    if http.request == nil do return
    disabled := WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_AUTHENTICATION
    if !WinHttpSetOption(http.request, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, size_of(disabled)) do return
    wide_headers := win.utf8_to_wstring(headers)
    if wide_headers == nil do return
    if !WinHttpSendRequest(http.request, wide_headers, max(u32), raw_data(body), u32(len(body)), u32(len(body)), 0) do return
    if !WinHttpReceiveResponse(http.request, nil) do return
    size := u32(size_of(http.status))
    if !WinHttpQueryHeaders(http.request, WINHTTP_QUERY_STATUS_CODE_NUMBER, nil, &http.status, &size, nil) do return
    ok = true
    return
}

@(private)
read_http :: proc(http: Http_Exchange, buffer: []byte, streaming := false) -> (count: int, ok: bool) {
    if time.tick_since(http.started) >= 120 * time.Second do return 0, false
    size_to_read := u32(len(buffer))
    if streaming {
        // WinHTTP may try to fill the entire read buffer. Query the buffered
        // bytes first so that a short SSE event can be forwarded promptly.
        available: u32
        if !WinHttpQueryDataAvailable(http.request, &available) do return 0, false
        if time.tick_since(http.started) >= 120 * time.Second do return 0, false
        // At the end, a successful zero-byte ReadData confirms EOF.
        size_to_read = min(size_to_read, max(available, 1))
    }
    size: u32
    ok = bool(WinHttpReadData(http.request, raw_data(buffer), size_to_read, &size))
    return int(size), ok
}

@(private)
read_body :: proc(http: Http_Exchange, limit: int) -> (body: string, ok: bool) {
    content := strings.builder_make(context.temp_allocator)
    buffer: [8192]byte
    for {
        count, read := read_http(http, buffer[:])
        if !read || strings.builder_len(content) + count > limit do return "", false
        if count == 0 do return strings.to_string(content), true
        strings.write_bytes(&content, buffer[:count])
    }
}

@(private)
lock_account :: proc(directory: string) -> win.HANDLE {
    if directory == "" || strings.contains_rune(directory, 0) do return win.INVALID_HANDLE_VALUE
    if os.make_directory_all(directory) != nil do return win.INVALID_HANDLE_VALUE
    path := win.utf8_to_wstring(fmt.tprintf("%s/chatgpt-session.lock", directory))
    if path == nil do return win.INVALID_HANDLE_VALUE
    deadline := time.tick_now()
    for {
        handle := win.CreateFileW(path, win.GENERIC_READ | win.GENERIC_WRITE, 0, nil, win.OPEN_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
        if handle != win.INVALID_HANDLE_VALUE do return handle
        if win.GetLastError() != win.ERROR_SHARING_VIOLATION || time.tick_since(deadline) >= time.Second * 35 do return win.INVALID_HANDLE_VALUE
        time.sleep(time.Millisecond * 50)
    }
}

@(private)
replace_session_file :: proc(source, target: string) -> bool {
    absolute, err := os.get_absolute_path(target, context.temp_allocator)
    if err != nil do return false
    name := win.utf8_to_utf16(absolute)
    if len(name) == 0 do return false
    unicode_source := win.utf8_to_wstring(source)
    if unicode_source == nil do return false
    sharing := win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE
    handle := win.CreateFileW(unicode_source, win.DELETE, sharing, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
    if handle == win.INVALID_HANDLE_VALUE do return false
    defer win.CloseHandle(handle)

    // FileRenameInfoEx permits replacement while an existing reader holds a
    // share-delete handle. That reader continues to see its original snapshot.
    Rename_Info :: struct {
        flags: u32,
        root: win.HANDLE,
        name_bytes: u32,
        name: [1]u16,
    }
    data := make([]byte, size_of(Rename_Info) + len(name) * size_of(u16), context.temp_allocator)
    info := cast(^Rename_Info)raw_data(data)
    FILE_RENAME_FLAG_REPLACE_IF_EXISTS :: 1
    FILE_RENAME_FLAG_POSIX_SEMANTICS :: 2
    FILE_RENAME_INFO_EX :: win.FILE_INFO_BY_HANDLE_CLASS(22)
    info.flags = FILE_RENAME_FLAG_REPLACE_IF_EXISTS | FILE_RENAME_FLAG_POSIX_SEMANTICS
    info.name_bytes = u32(len(name) * size_of(u16))
    copy((cast([^]u16)&info.name)[:len(name)], name)
    return bool(win.SetFileInformationByHandle(handle, FILE_RENAME_INFO_EX, info, u32(len(data))))
}
