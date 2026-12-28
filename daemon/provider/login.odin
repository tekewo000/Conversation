#+build windows
package provider

import "core:encoding/base64"
import "core:fmt"
import "core:mem/virtual"
import "core:net"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:time"
import "core:unicode/utf8"

@(private)
CALLBACK_PATH :: "/auth/callback"

@(private)
LOGIN_CANCELLED :: "ChatGPT sign-in was cancelled."

@(private)
login_gate: sync.Mutex

@(private)
login_active, login_cancelled: bool

cancel_login :: proc() {
    sync.mutex_lock(&login_gate)
    if login_active do login_cancelled = true
    sync.mutex_unlock(&login_gate)
}

@(private)
sign_in_cancelled :: proc() -> bool {
    sync.mutex_lock(&login_gate)
    defer sync.mutex_unlock(&login_gate)
    return login_cancelled
}

@(private)
Form_Field :: struct { key, value: string }

@(private)
encode_form :: proc(fields: ..Form_Field) -> string {
    encoded := strings.builder_make(context.temp_allocator)
    hex := "0123456789ABCDEF"
    for field, i in fields {
        if i > 0 do strings.write_byte(&encoded, '&')
        // All names are fixed ASCII identifiers chosen by this package.
        strings.write_string(&encoded, field.key)
        strings.write_byte(&encoded, '=')
        for index in 0..<len(field.value) {
            octet := field.value[index]
            switch {
            case 'a' <= octet && octet <= 'z', 'A' <= octet && octet <= 'Z', '0' <= octet && octet <= '9',
                 octet == '-', octet == '_', octet == '.', octet == '~':
                strings.write_byte(&encoded, octet)
            case octet == ' ':
                strings.write_byte(&encoded, '+')
            case:
                strings.write_byte(&encoded, '%')
                strings.write_byte(&encoded, hex[octet >> 4])
                strings.write_byte(&encoded, hex[octet & 15])
            }
        }
    }
    return strings.to_string(encoded)
}

@(private)
hex_value :: proc(octet: byte) -> int {
    if '0' <= octet && octet <= '9' do return int(octet - '0')
    lower := octet | 0x20
    if 'a' <= lower && lower <= 'f' do return int(lower - 'a') + 10
    return -1
}

@(private)
decode_form_value :: proc(text: string) -> (string, bool) {
    decoded := strings.builder_make(context.temp_allocator)
    for i := 0; i < len(text); i += 1 {
        octet := text[i]
        switch octet {
        case '+':
            octet = ' '
        case '%':
            if i + 2 >= len(text) do return "", false
            high, low := hex_value(text[i+1]), hex_value(text[i+2])
            if high < 0 || low < 0 do return "", false
            octet = byte(high * 16 + low)
            i += 2
        }
        if octet < ' ' || octet == 127 do return "", false
        strings.write_byte(&decoded, octet)
    }
    result := strings.to_string(decoded)
    return result, utf8.valid_string(result)
}

@(private)
random_url64 :: proc(size: int) -> string {
    random: [64]byte
    assert(size > 0 && size <= len(random))
    if win.BCryptGenRandom(nil, raw_data(random[:]), u32(size), win.BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0 do return ""
    return base64.encode(random[:size], base64.ENC_URL_TABLE, allocator=context.temp_allocator, options={.No_Padding})
}

@(private)
equal_state :: proc(expected, supplied: string) -> bool {
    if len(expected) == 0 || len(expected) != len(supplied) do return false
    difference: byte
    for i in 0..<len(expected) do difference |= expected[i] ~ supplied[i]
    return difference == 0
}

@(private)
callback_values :: proc(target, state, selected_client: string) -> (code, client: string, received, denied: bool) {
    if !strings.has_prefix(target, CALLBACK_PATH + "?") || strings.contains_rune(target, '#') do return
    fields := make(map[string]string, 8, context.temp_allocator)
    for pair in strings.split(target[len(CALLBACK_PATH)+1:], "&", context.temp_allocator) {
        key, value := pair, ""
        if separator := strings.index_byte(pair, '='); separator >= 0 {
            key, value = pair[:separator], pair[separator+1:]
        }
        name, name_ok := decode_form_value(key)
        text, text_ok := decode_form_value(value)
        if !name_ok || !text_ok || name == "" do return
        if _, exists := fields[name]; exists do return
        fields[name] = text
    }
    if !equal_state(state, fields["state"]) do return
    if _, exists := fields["error"]; exists do return "", "", true, true
    selected := selected_client
    if value, exists := fields["client_id"]; exists do selected = value
    if !valid_token(fields["code"]) || selected == "" || selected == "dynamic_agent_client" ||
       len(selected) > 512 || !valid_token(selected) || (selected_client != "" && selected != selected_client) {
        return
    }
    return fields["code"], selected, true, false
}

@(private)
callback_request :: proc(socket: net.TCP_Socket, host: string) -> string {
    if net.set_option(socket, .Receive_Timeout, 3 * time.Second) != nil do return ""
    if net.set_option(socket, .Send_Timeout, 3 * time.Second) != nil do return ""
    header: [8192]byte
    used := 0
    start := time.tick_now()
    for used < len(header) && time.tick_since(start) < 6 * time.Second {
        n, err := net.recv_tcp(socket, header[used:])
        if err != nil || n <= 0 do return ""
        used += n
        body := string(header[:used])
        end := strings.index(body, "\r\n\r\n")
        if end < 0 do continue
        if end+4 != used do return ""
        lines := strings.split(body[:end], "\r\n", context.temp_allocator)
        if len(lines) < 2 || len(lines) > 65 do return ""
        request := strings.split(lines[0], " ", context.temp_allocator)
        if len(request) != 3 || request[0] != "GET" || request[2] != "HTTP/1.1" do return ""
        host_seen := false
        for line in lines[1:] {
            separator := strings.index_byte(line, ':')
            if separator <= 0 || line[0] == ' ' || line[0] == '\t' do return ""
            key, value := line[:separator], line[separator+1:]
            if strings.equal_fold(key, "Host") {
                if host_seen || strings.trim_space(value) != host do return ""
                host_seen = true
            }
        }
        if !host_seen do return ""
        return strings.clone(request[1], context.temp_allocator)
    }
    return ""
}

@(private)
callback_page :: proc(socket: net.TCP_Socket, accepted: bool) {
    status := "200 OK" if accepted else "400 Bad Request"
    body := "ChatGPT sign-in response received. You can close this tab and return to Conversation." if accepted else
            "ChatGPT sign-in could not be confirmed. Return to Conversation."
    response := fmt.tprintf("HTTP/1.1 %s\r\nConnection: close\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nContent-Length: %d\r\n\r\n%s",
                            status, len(body), body)
    remaining := transmute([]byte)response
    for len(remaining) > 0 {
        n, err := net.send_tcp(socket, remaining)
        if err != nil || n <= 0 do return
        remaining = remaining[n:]
    }
}

@(private)
await_callback :: proc(listener: net.TCP_Socket, host, state, selected_client: string) -> (code, client, err: string) {
    started := time.tick_now()
    connections := 0
    for time.tick_since(started) < 5 * time.Minute && connections < 32 {
        if sign_in_cancelled() do return "", "", LOGIN_CANCELLED
        poll := win.WSA_POLLFD{fd=win.SOCKET(listener), events=win.POLLRDNORM}
        waiting := win.WSAPoll(&poll, 1, 250)
        if waiting < 0 do return "", "", "ChatGPT sign-in callback listener failed."
        if waiting == 0 || poll.revents & win.POLLRDNORM == 0 do continue
        client_socket, _, accept_err := net.accept_tcp(listener)
        if accept_err != nil do continue
        connections += 1
        target := callback_request(client_socket, host)
        callback_code, callback_client, received, denied := callback_values(target, state, selected_client)
        callback_page(client_socket, received && !denied)
        net.close(client_socket)
        if denied do return "", "", "ChatGPT sign-in was declined."
        if received do return callback_code, callback_client, ""
    }
    return "", "", "ChatGPT sign-in callback timed out."
}

login :: proc(directory: string) -> (err: string) {
    sync.mutex_lock(&login_gate)
    if login_active {
        sync.mutex_unlock(&login_gate)
        return "ChatGPT sign-in is already in progress."
    }
    login_active, login_cancelled = true, false
    sync.mutex_unlock(&login_gate)
    defer {
        sync.mutex_lock(&login_gate)
        login_active, login_cancelled = false, false
        sync.mutex_unlock(&login_gate)
    }
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil do return STORAGE_ERROR
    defer virtual.arena_destroy(&arena)
    context.temp_allocator = virtual.arena_allocator(&arena)
    lock := lock_account(directory)
    if lock == win.INVALID_HANDLE_VALUE do return "Could not open ChatGPT session storage."
    defer win.CloseHandle(lock)
    account, loaded := load_account(directory)
    if !loaded do return "Could not read the encrypted ChatGPT session."
    if account.host_id == "" {
        // ext_agent_host_id is an RFC 4122 UUID URN, as in the Android client.
        uuid: [16]byte
        if win.BCryptGenRandom(nil, raw_data(uuid[:]), len(uuid), win.BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0 {
            return "Could not initialize ChatGPT sign-in."
        }
        uuid[6] = uuid[6] & 0x0f | 0x40
        uuid[8] = uuid[8] & 0x3f | 0x80
        account.host_id = fmt.tprintf("urn:uuid:%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
            uuid[0], uuid[1], uuid[2], uuid[3], uuid[4], uuid[5], uuid[6], uuid[7],
            uuid[8], uuid[9], uuid[10], uuid[11], uuid[12], uuid[13], uuid[14], uuid[15])
        if !save_account(directory, account) do return STORAGE_ERROR
    }

    discovery, _, _, discovery_err := auth_object("/.well-known/openid-configuration", "")
    if sign_in_cancelled() do return LOGIN_CANCELLED
    if discovery_err != "" do return discovery_err
    if text_field(discovery, "issuer") != ISSUER || text_field(discovery, "authorization_endpoint") != ISSUER + AUTHORIZE_PATH ||
       text_field(discovery, "token_endpoint") != ISSUER + TOKEN_PATH || text_field(discovery, "jwks_uri") != ISSUER + JWKS_PATH ||
       text_field(discovery, "revocation_endpoint") != ISSUER + "/api/accounts/oauth/revoke" {
        return "ChatGPT authentication endpoints could not be verified."
    }

    verifier, state, nonce := random_url64(64), random_url64(32), random_url64(32)
    if verifier == "" || state == "" || nonce == "" do return "Could not initialize ChatGPT sign-in."
    digest := sha256(verifier)
    challenge := base64.encode(digest[:], base64.ENC_URL_TABLE, allocator=context.temp_allocator, options={.No_Padding})
    listener, listen_err := net.listen_tcp({net.IP4_Loopback, 0}, backlog=4)
    if listen_err != nil do return "Could not open the ChatGPT sign-in callback listener."
    listening := true
    defer if listening do net.close(listener)
    endpoint, bound_err := net.bound_endpoint(listener)
    if bound_err != nil || endpoint.port == 0 do return "Could not open the ChatGPT sign-in callback listener."
    host := fmt.tprintf("127.0.0.1:%d", endpoint.port)
    redirect := fmt.tprintf("http://%s%s", host, CALLBACK_PATH)
    selected_client := account.client_id if account.client_id != "" else account.pending_client
    fields := make([dynamic]Form_Field, 0, 14, context.temp_allocator)
    append(&fields, {"client_id", selected_client if selected_client != "" else "dynamic_agent_client"},
           {"ext_agent_host_id", account.host_id}, {"response_type", "code"}, {"redirect_uri", redirect},
           {"scope", SCOPES}, {"resource", RESOURCE}, {"state", state}, {"nonce", nonce},
           {"code_challenge_method", "S256"}, {"code_challenge", challenge})
    if selected_client == "" {
        append(&fields, {"agent_name_hint", "Conversation"})
    } else {
        if account.id_token != "" do append(&fields, {"id_token_hint", account.id_token})
        if account.email != "" do append(&fields, {"login_hint", account.email})
    }
    url := fmt.tprintf("%s%s?%s", ISSUER, AUTHORIZE_PATH, encode_form(..fields[:]))
    if sign_in_cancelled() do return LOGIN_CANCELLED
    opened := win.ShellExecuteW(nil, win.utf8_to_wstring("open"), win.utf8_to_wstring(url), nil, nil, win.SW_SHOWNORMAL)
    if uintptr(opened) <= 32 do return "Could not open the default browser for ChatGPT sign-in."
    code, client, callback_err := await_callback(listener, host, state, selected_client)
    net.close(listener)
    listening = false
    if sign_in_cancelled() do return LOGIN_CANCELLED
    if callback_err != "" do return callback_err
    if selected_client == "" {
        account.pending_client = client
        if !save_account(directory, account) do return STORAGE_ERROR
    }
    tokens, _, _, token_err := auth_object(TOKEN_PATH, encode_form(
        {"grant_type", "authorization_code"}, {"client_id", client}, {"code", code},
        {"code_verifier", verifier}, {"redirect_uri", redirect}, {"resource", RESOURCE},
    ))
    if sign_in_cancelled() do return LOGIN_CANCELLED
    if token_err != "" do return token_err
    jwks, _, _, jwks_err := auth_object(JWKS_PATH, "")
    if sign_in_cancelled() do return LOGIN_CANCELLED
    if jwks_err != "" do return jwks_err
    id_token := text_field(tokens, "id_token")
    claims, verified := verify_id_token(id_token, jwks, client, nonce, account.subject, time.to_unix_seconds(time.now()))
    if !verified do return "Could not verify the ChatGPT identity."
    if !apply_tokens(&account, tokens, true) do return "Invalid ChatGPT token response."
    account.client_id, account.pending_client, account.id_token = client, "", id_token
    account.subject, account.email = text_field(claims, "sub"), text_field(claims, "email")
    if !save_account(directory, account) do return STORAGE_ERROR
    return "" if has_scope(account.scope) else NO_SCOPE
}
