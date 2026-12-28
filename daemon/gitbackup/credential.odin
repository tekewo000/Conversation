#+build windows
package gitbackup

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"

Credential_Status :: enum { Valid, Invalid_Token, Local_Error, Pending_Rebind, Access, Permissions, Conflict, Remote_Error }

OFFLINE_TOKEN :: "github_pat_OFFLINE_CONVERSATION_VALID"
OFFLINE_REPLACEMENT :: "github_pat_OFFLINE_CONVERSATION_REPLACEMENT"

@(private)
Credential_Request :: struct {
    token: []byte,
    start: time.Tick,
}

@(private)
request_credential :: proc(data: rawptr, method, path: string, body: []byte) -> Response {
    op := cast(^Credential_Request)data
    remaining := 25*time.Second - time.tick_since(op.start)
    if remaining <= 0 do return {}
    // The only POST in preflight is verify_empty's read-only isEmpty query.
    return https_request_with_timeouts(&op.token, method, path, body, 3500, 4000, remaining)
}

// Local state and the recovery key must be usable before we contact GitHub.
// A mocked transport exercises the same preflight without transmitting a token.
validate_credential :: proc(directory, person: string, expected: Metadata, token: []byte,
                            mock: Transport = {}) -> Credential_Status {
    if !valid_token(token) do return .Invalid_Token
    if !valid_person(person) || !valid_repository(expected.repository) || expected.repository_id <= 0 do return .Local_Error
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    current, meta_ok := read_meta(directory)
    if !meta_ok || current.repository != expected.repository || current.repository_id != expected.repository_id do return .Local_Error
    key, key_ok := read_secret(directory, "recovery.dpapi")
    defer wipe(key)
    if !key_ok || len(key) != 32 do return .Local_Error
    prior, state_ok := read_state(directory, person, key, current)
    if !state_ok do return .Local_Error
    if os.exists(fmt.aprintf("%s/.git-rebind.json", directory)) do return .Pending_Rebind
    if mock.request != nil do return preflight(mock, key, person, current, prior)
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        return .Valid if string(token) == OFFLINE_TOKEN || string(token) == OFFLINE_REPLACEMENT else .Access
    } else {
        request := Credential_Request{token, time.tick_now()}
        return preflight({request_credential, &request}, key, person, current, prior)
    }
}

@(private)
preflight :: proc(transport: Transport, key: []byte, person: string, meta: Metadata, prior: State) -> Credential_Status {
    response := transport.request(transport.data, "GET", fmt.aprintf("/repos/%s", meta.repository), nil)
    if response.status == 401 || response.status == 403 || response.status == 404 do return .Access
    object, readable := response_object(response, 200)
    if !readable do return .Remote_Error
    repository, failure := parse_repository(object, meta.repository)
    archived, _ := object["archived"].(json.Boolean)
    disabled, _ := object["disabled"].(json.Boolean)
    if failure != .None || repository.id != meta.repository_id || archived || disabled ||
       (prior.branch != "" && repository.branch != prior.branch) {
        return .Conflict
    }
    push, permitted := child(object, "permissions")["push"].(json.Boolean)
    // GitHub documents Contents:read and Contents:write as necessary to view merge settings.
    _, can_view_merge := object["allow_merge_commit"].(json.Boolean)
    _, can_view_squash := object["allow_squash_merge"].(json.Boolean)
    _, can_view_rebase := object["allow_rebase_merge"].(json.Boolean)
    if !permitted || !push || !(can_view_merge || can_view_squash || can_view_rebase) do return .Permissions

    remote, remote_failure := read_remote(transport, repository, key, person)
    switch remote_failure {
    case .Remote: return .Remote_Error
    case .Conflict: return .Conflict
    case .Local: return .Local_Error
    case .None:
    }
    if remote.head == "" {
        if prior.head != "" || prior.cursor != 0 || !verify_empty(transport, repository) do return .Conflict
    } else if remote.manifest == nil {
        if prior.cursor != 0 || (prior.head != "" && prior.head != remote.head) do return .Conflict
    } else {
        complete, cursor, owned := owner(remote, person, repository.id)
        if !owned || cursor < prior.cursor || (!complete && cursor != 0) do return .Conflict
    }
    return .Valid
}
