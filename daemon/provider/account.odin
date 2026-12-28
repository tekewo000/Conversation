#+build windows
package provider

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import win "core:sys/windows"
import "core:time"
import "core:unicode/utf8"

@(private)
ISSUER :: "https://auth.openai.com"
@(private)
AUTH_HOST :: "auth.openai.com"
@(private)
API_HOST :: "api.openai.com"
@(private)
AUTHORIZE_PATH :: "/api/accounts/authorize"
@(private)
TOKEN_PATH :: "/api/accounts/oauth/token"
@(private)
JWKS_PATH :: "/.well-known/jwks.json"
@(private)
RESOURCE :: "https://api.openai.com/v1"
@(private)
SCOPES :: "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
@(private)
DIRECT_SCOPE :: "chatgpt.tokens.use.direct"
@(private)
BODY_LIMIT :: 2 * 1024 * 1024
@(private)
SESSION_LIMIT :: 1024 * 1024
@(private)
UNAUTHORIZED :: "ChatGPT session expired. Sign in again."
@(private)
STORAGE_ERROR :: "Could not save the ChatGPT session securely."
@(private)
NETWORK_ERROR :: "ChatGPT connection failed or timed out."
@(private)
NO_SCOPE :: "ChatGPT plan access is unavailable. Sign in again and grant access."

@(private)
Account :: struct {
    host_id, client_id, pending_client, subject, email: string,
    access_token, refresh_token, id_token, scope: string,
    expires_at: i64,
}

@(private)
object_field :: proc(v: json.Value) -> json.Object {
    obj, _ := v.(json.Object)
    return obj
}

@(private)
text_field :: proc(obj: json.Object, name: string) -> string {
    result, _ := obj[name].(string)
    return result
}

@(private)
parse_object :: proc(body: string) -> (json.Object, bool) {
    data := body
    if strings.has_prefix(data, "\xef\xbb\xbf") do data = data[3:]
    if !bounded_json_tokens(data) do return nil, false
    parser := json.make_parser(data, .JSON, parse_integers=true, allocator=context.temp_allocator)
    value, err := json.parse_value(&parser)
    if err != nil || parser.curr_token.kind != .EOF do return nil, false
    obj, ok := value.(json.Object)
    return obj, ok
}

@(private)
bounded_json_tokens :: proc(data: string) -> bool {
    if !utf8.valid_string(data) || strings.contains_rune(data, 0) do return false
    tokenizer := json.make_tokenizer(data, .JSON)
    depth := 0
    for {
        token, err := json.get_token(&tokenizer)
        if token.kind == .EOF do return depth == 0
        if err != nil do return false
        #partial switch token.kind {
        case .Open_Brace, .Open_Bracket:
            depth += 1
            if depth > 128 do return false
        case .Close_Brace, .Close_Bracket:
            depth -= 1
            if depth < 0 do return false
        }
    }
}

@(private)
valid_json_array :: proc(data: string) -> bool {
    if !bounded_json_tokens(data) do return false
    parser := json.make_parser(data, .JSON, allocator=mem.nil_allocator())
    return parser.curr_token.kind == .Open_Bracket && json.validate_array(&parser) && parser.curr_token.kind == .EOF
}

@(private)
account_path :: proc(directory: string) -> string {
    return fmt.tprintf("%s/chatgpt-session.dpapi", directory)
}

@(private)
load_account :: proc(directory: string) -> (Account, bool) {
    if directory == "" || strings.contains_rune(directory, 0) do return {}, false
    path := win.utf8_to_wstring(account_path(directory))
    if path == nil do return {}, false
    sharing := win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE
    file := win.CreateFileW(path, win.GENERIC_READ, sharing, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
    if file == win.INVALID_HANDLE_VALUE {
        err := win.GetLastError()
        return {}, err == win.ERROR_FILE_NOT_FOUND || err == win.ERROR_PATH_NOT_FOUND
    }
    defer win.CloseHandle(file)
    size: win.LARGE_INTEGER
    if !win.GetFileSizeEx(file, &size) || size <= 0 || size > SESSION_LIMIT do return {}, false
    encrypted := make([]byte, int(size), context.temp_allocator)
    count: u32
    if !win.ReadFile(file, raw_data(encrypted), u32(size), &count, nil) || count != u32(size) do return {}, false
    plain, decrypted := unprotect_data(encrypted, context.temp_allocator)
    if !decrypted do return {}, false
    defer for &octet in plain do octet = 0
    account: Account
    if json.unmarshal(plain, &account, .JSON, context.temp_allocator) != nil do return {}, false
    return account, true
}

@(private)
save_account :: proc(directory: string, account: Account) -> bool {
    plain, err := json.marshal(account, allocator=context.temp_allocator)
    if err != nil do return false
    defer for &octet in plain do octet = 0
    encrypted, ok := protect_data(plain, context.temp_allocator)
    if !ok || len(encrypted) > SESSION_LIMIT do return false

    path := account_path(directory)
    temporary, file_err := os.create_temp_file(directory, "chatgpt-session-*.tmp")
    if file_err != nil do return false
    temporary_path := strings.clone(os.name(temporary), context.temp_allocator)
    defer os.remove(temporary_path)
    written, write_err := os.write(temporary, encrypted)
    flushed := os.flush(temporary)
    closed := os.close(temporary)
    if write_err != nil || written != len(encrypted) || flushed != nil || closed != nil do return false
    return replace_session_file(temporary_path, path)
}

@(private)
has_scope :: proc(scope: string) -> bool {
    for value in strings.split(scope, " ", context.temp_allocator) {
        if value == DIRECT_SCOPE do return true
    }
    return false
}

@(private)
valid_token :: proc(value: string) -> bool {
    if len(value) == 0 || len(value) > 65536 do return false
    for index in 0..<len(value) {
        if value[index] <= ' ' || value[index] >= 127 do return false
    }
    return true
}

@(private)
usable_account :: proc(account: Account) -> bool {
    return account.host_id != "" && account.client_id != "" && account.subject != "" &&
           valid_token(account.access_token) && valid_token(account.refresh_token) && has_scope(account.scope)
}

ready :: proc(directory: string) -> bool {
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil do return false
    defer virtual.arena_destroy(&arena)
    context.temp_allocator = virtual.arena_allocator(&arena)
    account, ok := load_account(directory)
    return ok && usable_account(account)
}

@(private)
apply_tokens :: proc(account: ^Account, tokens: json.Object, initial: bool) -> bool {
    access, refresh := text_field(tokens, "access_token"), text_field(tokens, "refresh_token")
    expires, _ := tokens["expires_in"].(i64)
    if !valid_token(access) || !valid_token(refresh) || expires <= 0 || expires > 86400 ||
       !strings.equal_fold(text_field(tokens, "token_type"), "Bearer") {
        return false
    }
    if value, exists := tokens["scope"]; exists {
        scope, ok := value.(string)
        if !ok || len(scope) > 65536 do return false
        account.scope = scope
    } else if initial {
        return false
    }
    account.access_token = access
    account.refresh_token = refresh
    account.expires_at = time.to_unix_seconds(time.now()) + expires
    return true
}

@(private)
clear_tokens :: proc(account: ^Account) {
    account.access_token = ""
    account.refresh_token = ""
    account.id_token = ""
    account.scope = ""
    account.expires_at = 0
}

@(private)
invalidate_access :: proc(directory, rejected_token: string) {
    lock := lock_account(directory)
    if lock == win.INVALID_HANDLE_VALUE do return
    defer win.CloseHandle(lock)
    account, ok := load_account(directory)
    if ok && account.access_token == rejected_token {
        clear_tokens(&account)
        _ = save_account(directory, account)
    }
}

@(private)
error_code :: proc(body: string) -> string {
    obj, _ := parse_object(body)
    if value := text_field(obj, "error"); value != "" do return value
    return text_field(object_field(obj["error"]), "code")
}

@(private)
safe_http_error :: proc(status: u32, code: string) -> string {
    switch {
    case status == 401 || code == "invalid_grant":
        return UNAUTHORIZED
    case status == 429 || strings.has_prefix(code, "subscription_sharing_usage_"):
        return "ChatGPT plan usage limit reached or currently unavailable."
    case status == 403:
        return "ChatGPT denied access for this account or workspace."
    case status == 413 || code == "context_length_exceeded":
        return "ChatGPT input is too large."
    case status >= 500:
        return "ChatGPT is temporarily unavailable."
    }
    return "ChatGPT rejected the request."
}

@(private)
auth_object :: proc(path, form: string) -> (object: json.Object, status: u32, rejected: bool, err: string) {
    headers := "Accept: application/json\r\n"
    method := "GET"
    if form != "" {
        method = "POST"
        headers = "Accept: application/json\r\nContent-Type: application/x-www-form-urlencoded\r\n"
    }
    http, opened := open_http(AUTH_HOST, path, method, headers, transmute([]byte)form)
    if !opened do return nil, 0, false, NETWORK_ERROR
    defer close_http(http)
    limit := BODY_LIMIT if http.status == 200 else 65536
    body, read := read_body(http, limit)
    if http.status != 200 {
        code := error_code(body) if read else ""
        return nil, http.status, http.status == 401 || code == "invalid_grant", safe_http_error(http.status, code)
    }
    if !read do return nil, http.status, false, NETWORK_ERROR
    parsed, ok := parse_object(body)
    if !ok do return nil, http.status, false, "Could not read the ChatGPT authentication response."
    return parsed, http.status, false, ""
}

@(private)
access_token :: proc(directory: string) -> (token, err: string) {
    lock := lock_account(directory)
    if lock == win.INVALID_HANDLE_VALUE do return "", "Could not open ChatGPT session storage."
    defer win.CloseHandle(lock)
    account, loaded := load_account(directory)
    if !loaded do return "", "Could not read the encrypted ChatGPT session."
    if !usable_account(account) do return "", "Sign in to ChatGPT to continue."
    if account.expires_at > time.to_unix_seconds(time.now()) + 60 do return account.access_token, ""

    // Fetch keys before requesting a possible refresh-token rotation.
    jwks, _, _, keys_err := auth_object(JWKS_PATH, "")
    if keys_err != "" do return "", keys_err
    tokens, _, rejected, refresh_err := auth_object(TOKEN_PATH, encode_form(
        {"grant_type", "refresh_token"}, {"client_id", account.client_id},
        {"refresh_token", account.refresh_token}, {"resource", RESOURCE},
    ))
    if rejected {
        clear_tokens(&account)
        if !save_account(directory, account) do return "", STORAGE_ERROR
    }
    if refresh_err != "" do return "", refresh_err
    if _, exists := tokens["id_token"]; exists {
        id_token := text_field(tokens, "id_token")
        claims, verified := verify_id_token(id_token, jwks, account.client_id, "", account.subject, time.to_unix_seconds(time.now()))
        if !verified do return "", "Could not verify the refreshed ChatGPT identity."
        account.id_token = id_token
        if email := text_field(claims, "email"); email != "" do account.email = email
    }
    if !apply_tokens(&account, tokens, false) do return "", "Invalid ChatGPT token refresh response."
    if !save_account(directory, account) do return "", STORAGE_ERROR
    if !has_scope(account.scope) do return "", NO_SCOPE
    return account.access_token, ""
}
