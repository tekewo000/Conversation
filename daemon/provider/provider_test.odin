#+build windows
package provider

import "core:encoding/json"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import win "core:sys/windows"
import "core:time"

@(test)
session_storage :: proc(t: ^testing.T) {
    directory, err := os.make_directory_temp("", "conversation-provider-*", context.temp_allocator)
    testing.expect(t, err == nil)
    if err != nil do return
    defer os.remove(directory)
    defer os.remove(account_path(directory))
    defer os.remove(strings.concatenate({directory, "/chatgpt-session.lock"}, context.temp_allocator))
    testing.expect(t, !ready(directory))
    lock := lock_account(directory)
    testing.expect(t, lock != win.INVALID_HANDLE_VALUE)
    if lock == win.INVALID_HANDLE_VALUE do return
    defer win.CloseHandle(lock)
    old := Account{host_id="host", client_id="client", subject="subject", access_token="fixture-access",
                   refresh_token="fixture-refresh", scope=DIRECT_SCOPE, expires_at=1700000060}
    testing.expect(t, save_account(directory, old))
    testing.expect(t, ready(directory))
    bytes, read_err := os.read_entire_file(account_path(directory), context.temp_allocator)
    testing.expect(t, read_err == nil && !strings.contains(string(bytes), "fixture-access"))

    // A status read may overlap replacement. Windows must permit replacement with an open reader.
    shared := win.CreateFileW(win.utf8_to_wstring(account_path(directory)), win.GENERIC_READ,
        win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
    testing.expect(t, shared != win.INVALID_HANDLE_VALUE)
    fresh := old
    fresh.access_token = "fixture-renewed"
    testing.expect(t, save_account(directory, fresh))
    if shared != win.INVALID_HANDLE_VALUE do win.CloseHandle(shared)
    loaded, ok := load_account(directory)
    testing.expect(t, ok && loaded == fresh)
    clear_tokens(&fresh)
    testing.expect(t, save_account(directory, fresh))
    testing.expect(t, !ready(directory))
}

@(test)
callback_rules :: proc(t: ^testing.T) {
    testing.expect(t, encode_form({"scope", "a b&あ"}, {"state", "-_."}) == "scope=a+b%26%E3%81%82&state=-_.")
    code, client, received, denied := callback_values("/auth/callback?state=example&code=code%2Dx&client_id=client", "example", "")
    testing.expect(t, received && !denied && code == "code-x" && client == "client")
    _, _, denied_received, explicit_denied := callback_values("/auth/callback?state=example&error=access_denied", "example", "")
    testing.expect(t, denied_received && explicit_denied)
    invalid_routes := []string{
        "/auth/callback?state=example&state=example&code=code&client_id=client",
        "/auth/callback?state=example&code=code&client_id=other",
        "/auth/callback?state=different&code=code&client_id=client",
        "/auth/callback?state=example&code=%zz&client_id=client",
        "/auth/callback?state=example&code=code&client_id=client#fragment",
        "/wrong?state=example&code=code&client_id=client",
    }
    for route in invalid_routes {
        _, _, accepted, _ := callback_values(route, "example", "client")
        testing.expect(t, !accepted)
    }
}

@(test)
loopback_callback :: proc(t: ^testing.T) {
    listener, err := net.listen_tcp({net.IP4_Loopback, 0})
    testing.expect(t, err == nil)
    if err != nil do return
    defer net.close(listener)
    endpoint, bound := net.bound_endpoint(listener)
    testing.expect(t, bound == nil && endpoint.port != 0 && endpoint.address == net.Address(net.IP4_Loopback))
    if bound != nil do return
    sender, dial_err := net.dial_tcp(endpoint)
    testing.expect(t, dial_err == nil)
    if dial_err != nil do return
    defer net.close(sender)
    header := "GET /auth/callback?state=fixture&code=one&client_id=from-browser HTTP/1.1\r\nHost: 127.0.0.1:8080\r\n\r\n"
    sent, send_err := net.send_tcp(sender, transmute([]byte)header)
    testing.expect(t, send_err == nil && sent == len(header))
    if send_err != nil || sent != len(header) do return
    code, client, result := await_callback(listener, "127.0.0.1:8080", "fixture", "")
    testing.expect(t, result == "" && code == "one" && client == "from-browser")
    response: [1024]byte
    received, recv_err := net.recv_tcp(sender, response[:])
    testing.expect(t, recv_err == nil && strings.has_prefix(string(response[:received]), "HTTP/1.1 200 OK"))
}

@(test)
identity_signature :: proc(t: ^testing.T) {
    // Public JWT and key from a throwaway 2048-bit test key. No account credentials.
    TOKEN :: "eyJhbGciOiJSUzI1NiIsImtpZCI6ImZpeHR1cmUta2V5In0.eyJpc3MiOiJodHRwczovL2F1dGgub3BlbmFpLmNvbSIsImF1ZCI6ImZpeHR1cmUtY2xpZW50Iiwic3ViIjoiZml4dHVyZS11c2VyIiwibm9uY2UiOiJmaXh0dXJlLW5vbmNlIiwiaWF0IjoxNzAwMDAwMDAwLCJleHAiOjE3MDAwMDAwNjB9.jei4a87X-DgySOfQD1hz7oZJsk_6WHSaFkopKJJ9IcKehs7ETF2Jcnyf5SiUkbn_-UyYcMC5aVTvoqp2lUTeUq06yuUm0pJWczeY46cGMAxKsZkOy5PJ2Mw39vwsxLimLXslhlumYbT7xQppqo9uSlbbxYbvtwVRzuGIGEL6NaAdihKjRh2HbVbwktyOrBKVp4wfy5p1rctlglMRQtGNezo8DhYWHeemBx8yc1VUpD8oDIrChhcFfmKMyuGhmZcwFAs8eIHYpyO1MDUlYNP1yGUIxbPTvG1USfeWTZtdITydHRMqTN1ECaD7Ixw_F8rxHllumspfzivzNAh-feEocw"
    KEYS :: `{"keys":[{"kty":"RSA","alg":"RS256","use":"sig","key_ops":["verify"],"kid":"fixture-key","e":"AQAB","n":"qJYiVMAIBLDZBz9IuQPsH9KAxD41tYiYyEh-wF3flxsvLnezAgOjdlVkQs6DtEykC-lnIQMR-4hVMaCnNgsD2JS3_tLv3M3HIa8jXfzgJdJ9eykhNLYyIGRLFqDtUgLOtqCEHkhYPCF0P6ks_uIirlmr78ZsL1jugUpxj1K8kpnFXVq2zPbi0H5Z0jwFXmzl1wZ1qKlzh5VQprUftJq99G_jXWFdYw7xppViU-k0lUMlhkkWlejSPBtIIkg9VvNLpLq7siAu1ApCnLvcAUG1tfZt-_a57akS8NED_EFTvHtXuO3hgHO6KEYbqDKZ2A4fD8sFgX7FWtaE8ULKMF812Q"}]}`
    keys, parsed := parse_object(KEYS)
    testing.expect(t, parsed)
    claims, verified := verify_id_token(TOKEN, keys, "fixture-client", "fixture-nonce", "fixture-user", 1700000020)
    testing.expect(t, verified && text_field(claims, "sub") == "fixture-user")
    _, wrong_client := verify_id_token(TOKEN, keys, "wrong-client", "fixture-nonce", "fixture-user", 1700000020)
    _, wrong_nonce := verify_id_token(TOKEN, keys, "fixture-client", "wrong-nonce", "fixture-user", 1700000020)
    _, wrong_user := verify_id_token(TOKEN, keys, "fixture-client", "fixture-nonce", "wrong-user", 1700000020)
    _, expired := verify_id_token(TOKEN, keys, "fixture-client", "fixture-nonce", "fixture-user", 1700000080)
    token := TOKEN
    changed := strings.concatenate({token[:len(token)-2], "AA"}, context.temp_allocator)
    _, tampered := verify_id_token(changed, keys, "fixture-client", "fixture-nonce", "fixture-user", 1700000020)
    testing.expect(t, !wrong_client && !wrong_nonce && !wrong_user && !expired && !tampered)
}

@(test)
request_json :: proc(t: ^testing.T) {
    body, err := response_body("model\"slug", "指示\nline", `[{"role":"user","content":"text"}]`)
    object, ok := parse_object(body)
    input, input_ok := object["input"].(json.Array)
    stream, _ := object["stream"].(bool)
    store, _ := object["store"].(bool)
    testing.expectf(t, err == "" && ok && input_ok && len(input) == 1 && stream && !store,
                    "fixture request error=%q parsed=%v input=%v count=%d body=%q", err, ok, input_ok, len(input), body)
    testing.expect(t, text_field(object, "model") == "model\"slug" && text_field(object, "instructions") == "指示\nline")
    testing.expect(t, text_field(object, "service_tier") == "default")
    _, has_reasoning := object["reasoning"]
    testing.expect(t, !has_reasoning)
    configured, configured_err := response_body("model", "", `[{"role":"user","content":"text"}]`, "high", true, "conv:person-1")
    configured_object, configured_ok := parse_object(configured)
    testing.expect(t, configured_err == "" && configured_ok && text_field(configured_object, "service_tier") == "priority")
    testing.expect(t, text_field(object_field(configured_object["reasoning"]), "effort") == "high")
    testing.expect(t, text_field(configured_object, "prompt_cache_key") == "conv:person-1")
    long_key := strings.repeat("a", 65)
    defer delete(long_key)
    _, bad_cache_err := response_body("valid", "", `[{"role":"user","content":"text"}]`, "", false, long_key)
    testing.expect(t, bad_cache_err != "")
    _, bad_err := response_body("valid", "", "[] {}")
    testing.expect(t, bad_err != "")
}

@(test)
model_catalog :: proc(t: ^testing.T) {
    models := parse_catalog(`{"models":[
      {"slug":"hidden","display_name":"Hidden","visibility":"hidden"},
      {"slug":"fast","display_name":"Fast","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"},{"effort":"low"}],"service_tiers":[{"id":"default"},{"id":"priority"}]},
      {"slug":"standard","display_name":"Standard","visibility":"list","service_tiers":[],"additional_speed_tiers":["fast"]},
      {"slug":"legacy","display_name":"Legacy","visibility":"list","additional_speed_tiers":["fast"]}
    ]}`)
    assert(len(models) == 3)
    testing.expect(t, models[0].id == "fast" && models[0].fast && len(models[0].efforts) == 2 && models[0].efforts[1] == "high")
    testing.expect(t, models[1].id == "standard" && !models[1].fast && len(models[1].efforts) == 0)
    testing.expect(t, models[2].id == "legacy" && models[2].fast)
}

@(private)
collect_delta :: proc(value: string, data: rawptr) {
    strings.write_string(cast(^strings.Builder)data, value)
}

@(test)
chunked_stream :: proc(t: ^testing.T) {
    arena: virtual.Arena
    testing.expect(t, virtual.arena_init_growing(&arena) == nil)
    defer virtual.arena_destroy(&arena)
    deltas := strings.builder_make(context.temp_allocator)
    stream := new_response_stream(collect_delta, &deltas, context.temp_allocator, context.temp_allocator)
    wire := "\xef\xbb\xbf: comment\r\n\r\n" +
        "data: {\"type\":\"response.output_item.added\",\"item\":{\"type\":\"message\",\"channel\":\"analysis\",\"id\":\"hidden\"}}\r\n\r\n" +
        "data: {\"type\":\"response.output_text.delta\",\"item_id\":\"hidden\",\"delta\":\"secret\"}\n\n" +
        "data: {\"type\":\"response.output_text.delta\",\n" +
        "data: \"item_id\":\"public\",\"delta\":\"今日\"}\r\r" +
        "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"今日は\"}]}]}}\r\n\r\n"
    answer := ""
    for i in 0..<len(wire) {
        result, err := ingest_stream(&stream, transmute([]byte)wire[i:i+1], &arena, context.allocator)
        testing.expect(t, err == "")
        if err != "" do return
        if result != "" {
            answer = result
            break
        }
    }
    defer delete(answer)
    testing.expect(t, answer == "今日は" && strings.to_string(deltas) == answer)
}

@(test)
response_endings :: proc(t: ^testing.T) {
    arena: virtual.Arena
    testing.expect(t, virtual.arena_init_growing(&arena) == nil)
    defer virtual.arena_destroy(&arena)
    broken := new_response_stream(nil, nil, context.temp_allocator, context.temp_allocator)
    marker := "data: [DONE]\n\n"
    answer, err := ingest_stream(&broken, transmute([]byte)marker, &arena, context.allocator)
    testing.expect(t, answer == "" && err == INCOMPLETE_STREAM)
    interrupted := new_response_stream(nil, nil, context.temp_allocator, context.temp_allocator)
    _, err = finish_stream(&interrupted, context.allocator)
    testing.expect(t, err == INCOMPLETE_STREAM)
    fallback := new_response_stream(nil, nil, context.temp_allocator, context.temp_allocator)
    plain := `{"object":"response","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"fixture"}]}]}`
    _, err = ingest_stream(&fallback, transmute([]byte)plain, &arena, context.allocator)
    testing.expect(t, err == "")
    final, final_err := finish_stream(&fallback, context.allocator)
    defer delete(final)
    testing.expect(t, final_err == "" && final == "fixture")
}

@(private)
serve_split_body :: proc(listener: net.TCP_Socket, next: win.HANDLE) {
    readiness := win.WSA_POLLFD{fd=win.SOCKET(listener), events=win.POLLRDNORM}
    if win.WSAPoll(&readiness, 1, 3000) <= 0 do return
    socket, _, err := net.accept_tcp(listener)
    if err != nil do return
    defer net.close(socket)
    if net.set_option(socket, .Receive_Timeout, 3 * time.Second) != nil do return
    request_bytes: [2048]byte
    used := 0
    for used < len(request_bytes) {
        count, read_err := net.recv_tcp(socket, request_bytes[used:])
        if read_err != nil || count == 0 do return
        used += count
        if strings.contains(string(request_bytes[:used]), "\r\n\r\n") do break
    }
    headers := "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 6\r\n\r\nabc"
    sent, send_err := net.send_tcp(socket, transmute([]byte)headers)
    if send_err != nil || sent != len(headers) do return
    if win.WaitForSingleObject(next, 2000) != win.WAIT_OBJECT_0 do return
    tail := "def"
    net.send_tcp(socket, transmute([]byte)tail)
}

@(test)
winhttp_reads_available_bytes :: proc(t: ^testing.T) {
    listener, err := net.listen_tcp({net.IP4_Loopback, 0})
    if !testing.expect(t, err == nil) do return
    defer net.close(listener)
    endpoint, bound := net.bound_endpoint(listener)
    if !testing.expect(t, bound == nil && endpoint.port > 0) do return
    next := win.CreateEventW(nil, false, false, nil)
    if !testing.expect(t, next != nil) do return
    defer win.CloseHandle(next)
    server := thread.create_and_start_with_poly_data2(listener, next, serve_split_body)
    if !testing.expect(t, server != nil) do return
    defer thread.destroy(server)
    defer thread.join(server)
    defer win.SetEvent(next)

    // Use plain HTTP exclusively for the in-process loopback fixture.
    http := Http_Exchange{started=time.tick_now()}
    defer close_http(http)
    http.session = WinHttpOpen(win.utf8_to_wstring("Conversation-Provider-Test"), 1, nil, nil, 0)
    if !testing.expect(t, http.session != nil) do return
    WinHttpSetTimeouts(http.session, 3000, 3000, 3000, 3000)
    http.connection = WinHttpConnect(http.session, win.utf8_to_wstring("127.0.0.1"), u16(endpoint.port), 0)
    if !testing.expect(t, http.connection != nil) do return
    http.request = WinHttpOpenRequest(http.connection, win.utf8_to_wstring("GET"), win.utf8_to_wstring("/"), nil, nil, nil, 0)
    if !testing.expect(t, http.request != nil) do return
    if !testing.expect(t, bool(WinHttpSendRequest(http.request, nil, 0, nil, 0, 0, 0))) do return
    if !testing.expect(t, bool(WinHttpReceiveResponse(http.request, nil))) do return
    buffer: [8192]byte
    count, read := read_http(http, buffer[:], streaming=true)
    if !testing.expect(t, read && count == 3 && string(buffer[:3]) == "abc") do return
    win.SetEvent(next)
    count, read = read_http(http, buffer[:], streaming=true)
    testing.expect(t, read && count == 3 && string(buffer[:3]) == "def")
    count, read = read_http(http, buffer[:], streaming=true)
    testing.expect(t, read && count == 0)
}
