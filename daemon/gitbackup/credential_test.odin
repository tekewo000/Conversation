#+build windows
#+feature dynamic-literals
package gitbackup

import "core:encoding/json"
import "core:mem"
import "core:testing"

Credential_Fixture :: struct {
    remote: Fixture,
    response_status: int,
    push, show_merge_settings: bool,
    writes: int,
}

credential_fixture_request :: proc(data: rawptr, method, path: string, body: []byte) -> Response {
    fixture := cast(^Credential_Fixture)data
    if method != "GET" {
        fixture.writes += 1
        return {403, nil}
    }
    if path == "/repos/owner/archive" {
        if fixture.response_status != 200 do return {fixture.response_status, nil}
        object := json.Object{
            "id" = json.Integer(fixture.remote.repository_id), "default_branch" = json.String(fixture.remote.branch),
            "private" = json.Boolean(fixture.remote.is_private), "full_name" = json.String("Owner/Archive"),
            "permissions" = json.Object{"push" = json.Boolean(fixture.push)},
        }
        if fixture.show_merge_settings do object["allow_merge_commit"] = json.Boolean(false)
        return fixture_response(200, object)
    }
    return fixture_request(&fixture.remote, method, path, body)
}

@(test)
validate_backup_access_without_writes :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    key: [32]byte
    meta := Metadata{DISPLAY, REPO, 42}
    prior := State{INIT_HEAD, 0, 42, REPO, BRANCH}
    fixture := Credential_Fixture{
        remote={allocator=context.allocator, head=INIT_HEAD, branch=BRANCH, repository_id=42,
                is_private=true, files=make(map[string][]byte)},
        response_status=200, push=true, show_merge_settings=true,
    }
    archive, sealed := data_seal(key[:], PERSON, "backup", "archive.json", canonical_line(marker(PERSON, 42)))
    assert(sealed)
    fixture.remote.files["archive.enc"] = archive
    transport := Transport{credential_fixture_request, &fixture}
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Valid)

    fixture.response_status = 403
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Access)
    fixture.response_status = 200
    fixture.show_merge_settings = false
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Permissions)
    fixture.show_merge_settings = true
    fixture.push = false
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Permissions)
    fixture.push = true
    fixture.remote.repository_id = 43
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Conflict)
    fixture.remote.repository_id = 42
    fixture.remote.is_private = false
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Conflict)
    fixture.remote.is_private = true
    fixture.remote.branch = "other"
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Conflict)
    fixture.remote.branch = BRANCH
    prior.cursor = 1
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Conflict)
    prior.cursor = 0
    wrong_key: [32]byte
    wrong_key[0] = 1
    testing.expect_value(t, preflight(transport, wrong_key[:], PERSON, meta, prior), .Conflict)
    fixture.remote.head = ""
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, prior), .Conflict)
    testing.expect_value(t, preflight(transport, key[:], PERSON, meta, {}), .Valid)
    testing.expect_value(t, fixture.writes, 0)
}
