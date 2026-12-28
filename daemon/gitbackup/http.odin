#+build windows
package gitbackup

import "core:crypto"
import "core:fmt"
import "core:strings"
import win "core:sys/windows"
import "core:time"

foreign import winhttp "system:Winhttp.lib"

Http_Handle :: distinct rawptr

@(default_calling_convention="system")
foreign winhttp {
    WinHttpOpen :: proc(agent: win.LPCWSTR, access: u32, proxy, bypass: win.LPCWSTR, flags: u32) -> Http_Handle ---
    WinHttpConnect :: proc(session: Http_Handle, server: win.LPCWSTR, port: u16, reserved: u32) -> Http_Handle ---
    WinHttpOpenRequest :: proc(connection: Http_Handle, method, path, version, referrer: win.LPCWSTR, accepts: ^win.LPCWSTR, flags: u32) -> Http_Handle ---
    WinHttpSetTimeouts :: proc(handle: Http_Handle, resolve, connect, send, receive: i32) -> win.BOOL ---
    WinHttpSetOption :: proc(handle: Http_Handle, option: u32, value: rawptr, size: u32) -> win.BOOL ---
    WinHttpSendRequest :: proc(request: Http_Handle, headers: win.LPCWSTR, header_length: u32, body: rawptr, body_length, total_length: u32, user: uintptr) -> win.BOOL ---
    WinHttpReceiveResponse :: proc(request: Http_Handle, reserved: rawptr) -> win.BOOL ---
    WinHttpQueryHeaders :: proc(request: Http_Handle, info: u32, name: win.LPCWSTR, buffer: rawptr, size, index: ^u32) -> win.BOOL ---
    WinHttpReadData :: proc(request: Http_Handle, buffer: rawptr, size: u32, received: ^u32) -> win.BOOL ---
    WinHttpCloseHandle :: proc(handle: Http_Handle) -> win.BOOL ---
}

https_request :: proc(data: rawptr, method, path: string, body: []byte) -> Response {
    return https_request_with_timeouts(data, method, path, body, 15000, 30000, 120*time.Second)
}

https_request_with_timeouts :: proc(data: rawptr, method, path: string, body: []byte,
                                    connect_timeout, io_timeout: i32, total: time.Duration) -> Response {
    if data == nil || (method != "GET" && method != "POST" && method != "PUT") ||
       (path != "/graphql" && !strings.has_prefix(path, "/repos/")) || len(body) > 64 * 1024 * 1024 {
        return {}
    }
    token := (cast(^[]byte)data)^
    if !valid_token(token) do return {}
    started := time.tick_now()
    WINHTTP_ACCESS_TYPE_NO_PROXY :: 1
    WINHTTP_FLAG_SECURE :: 0x00800000
    WINHTTP_OPTION_DISABLE_FEATURE :: 63
    WINHTTP_DISABLE_COOKIES :: u32(1)
    WINHTTP_DISABLE_REDIRECTS :: u32(2)
    WINHTTP_DISABLE_AUTHENTICATION :: u32(4)
    WINHTTP_QUERY_STATUS_CODE_NUMBER :: u32(19 | 0x20000000)

    session := WinHttpOpen(win.utf8_to_wstring("Conversation-PC", context.allocator), WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
    if session == nil do return {}
    defer WinHttpCloseHandle(session)
    if !WinHttpSetTimeouts(session, connect_timeout, connect_timeout, io_timeout, io_timeout) do return {}
    connection := WinHttpConnect(session, win.utf8_to_wstring("api.github.com", context.allocator), 443, 0)
    if connection == nil do return {}
    defer WinHttpCloseHandle(connection)
    request := WinHttpOpenRequest(connection, win.utf8_to_wstring(method, context.allocator), win.utf8_to_wstring(path, context.allocator),
                                  nil, nil, nil, WINHTTP_FLAG_SECURE)
    if request == nil do return {}
    defer WinHttpCloseHandle(request)
    disabled := WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_AUTHENTICATION
    if !WinHttpSetOption(request, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, size_of(disabled)) do return {}
    headers := fmt.aprintf("Authorization: Bearer %s\r\nAccept: application/vnd.github+json\r\n" +
                           "X-GitHub-Api-Version: 2026-03-10\r\nContent-Type: application/json; charset=utf-8\r\n", string(token))
    defer wipe(bytes(headers))
    wide_headers := win.utf8_to_wstring(headers, context.allocator)
    if wide_headers == nil do return {}
    defer crypto.zero_explicit(rawptr(wide_headers), (len(headers) + 1) * size_of(u16))
    if !WinHttpSendRequest(request, wide_headers, max(u32), raw_data(body), u32(len(body)), u32(len(body)), 0) ||
       !WinHttpReceiveResponse(request, nil) {
        return {}
    }
    status: u32
    size := u32(size_of(status))
    if !WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE_NUMBER, nil, &status, &size, nil) do return {}
    if status < 200 || status >= 300 do return {int(status), nil}
    result := strings.builder_make()
    buffer: [8192]byte
    for time.tick_since(started) < total {
        read: u32
        if !WinHttpReadData(request, &buffer, len(buffer), &read) || strings.builder_len(result) + int(read) > 4 * 1024 * 1024 do return {}
        if read == 0 do return {int(status), bytes(strings.to_string(result))}
        strings.write_bytes(&result, buffer[:int(read)])
    }
    return {}
}
