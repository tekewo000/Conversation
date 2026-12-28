#+feature dynamic-literals
package gitbackup

import "../provider"
import "core:crypto/aead"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

PERSON :: "41a0c8d0-c54e-4355-8d20-1648828ba149"
SOURCE :: "# 人物\r\n好きな色: 青🪻\r\n"
DISPLAY :: "さき"
REPO :: "owner/archive"
BRANCH :: "backup/data"
INIT_HEAD :: "0000000000000000000000000000000000000001"
FIRST_HEAD :: "0000000000000000000000000000000000000002"
SECOND_HEAD :: "0000000000000000000000000000000000000003"

Fixture :: struct {
    allocator: mem.Allocator,
    head, parent, branch: string,
    repository_id: i64,
    is_private, lose_response: bool,
    files: map[string][]byte,
    writes, commit_count, calls: int,
    through: i64,
    attachment: string,
}

@(test)
backup_continues_encrypted_android_history_and_recovers_lost_writes :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    directory, directory_error := os.make_directory_temp("", "conversation-github-test-", context.allocator)
    if !testing.expect(t, directory_error == nil) do return
    defer os.remove_all(directory)
    assert(os.make_directory(fmt.aprintf("%s/media", directory)) == nil)

    key: [32]byte
    for &value, i in key do value = byte(i)
    assert(store_dpapi_fixture(directory, "recovery.dpapi", key[:]))
    assert(store_dpapi_fixture(directory, "meta.dpapi", bytes(`{"display_name":"さき","repository":"owner/archive","repository_id":42}`)))
    assert(store_cdat_fixture(directory, "person.md", key[:], bytes(SOURCE)))
    assert(store_cdat_fixture(directory, "display-name.json", key[:], bytes(`{"format":1,"name":"さき"}`)))
    attachment := bytes("移行テストの添付ファイル\n")
    filename := fmt.aprintf("%s.txt", sha256(attachment))
    assert(store_cdat_fixture(directory, fmt.aprintf("media/%s", filename), key[:], attachment))
    png := "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
    picture, decode_err := base64.decode(png)
    assert(decode_err == nil)
    assert(replace_file(directory, "icon.png", fixture_image(key[:], "icon.png", picture)))
    image_name := fmt.aprintf("%s.png", sha256(picture))
    assert(replace_file(directory, fmt.aprintf("media/%s", image_name), fixture_image(key[:], image_name, picture)))

    mock := Fixture{allocator = context.allocator, repository_id = 42, branch = BRANCH,
                    is_private = true, files = make(map[string][]byte), through = 1}
    transport := Transport{fixture_request, &mock}
    status, cursor := run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    testing.expect_value(t, status, .Not_Configured)
    testing.expect_value(t, cursor, 0)
    testing.expect_value(t, mock.calls, 0)
    assert(configure(directory, PERSON, bytes("github_pat_synthetic_test_only")))
    testing.expect(t, enabled(directory))
    mock.attachment = fmt.aprintf("[添付](attachment:%s) ![画像](attachment:%s)", filename, image_name)
    mock.lose_response = true
    status, cursor = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    if !testing.expect_value(t, status, .Recovered) do return
    testing.expect_value(t, cursor, 1)
    testing.expect_value(t, mock.writes, 2)
    testing.expect_value(t, mock.head, FIRST_HEAD)
    assert(os.is_file(fmt.aprintf("%s/%s", directory, SYNC_FILE)))
    android_state :: `{"head":"0000000000000000000000000000000000000002","cursor":1,"repository_id":42,"repo":"owner/archive","branch":"backup/data"}`
    assert(store_cdat_fixture(directory, SYNC_FILE, key[:], bytes(android_state)))
    loaded, loaded_ok := read_state(directory, PERSON, key[:], Metadata{DISPLAY, REPO, 42})
    testing.expect(t, loaded_ok)
    testing.expect_value(t, loaded.cursor, 1)
    testing.expect_value(t, loaded.head, FIRST_HEAD)

    mock.through = 2
    mock.branch = "changed"
    status, cursor = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    testing.expect_value(t, status, .Conflict)
    testing.expect_value(t, cursor, 1)
    mock.branch = BRANCH
    mock.repository_id = 43
    status, _ = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    testing.expect_value(t, status, .Conflict)
    mock.repository_id = 42
    mock.is_private = false
    status, _ = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    testing.expect_value(t, status, .Conflict)
    mock.is_private = true
    testing.expect_value(t, mock.writes, 2)

    status, cursor = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    if !testing.expect_value(t, status, .Synced) do return
    testing.expect_value(t, cursor, 2)
    testing.expect_value(t, mock.writes, 3)
    testing.expect_value(t, mock.head, SECOND_HEAD)
    status, cursor = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    testing.expect_value(t, status, .Unchanged)
    testing.expect_value(t, cursor, 2)
    testing.expect_value(t, mock.writes, 3)
    assert(store_cdat_fixture(directory, SYNC_FILE, key[:], bytes(android_state)))
    mock.through = 3
    status, cursor = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    testing.expect_value(t, status, .More)
    testing.expect_value(t, cursor, 2)
    testing.expect_value(t, mock.writes, 3)
    mock.head = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    status, cursor = run_with_transport(directory, PERSON, fixture_delta, &mock, transport)
    testing.expect_value(t, status, .Conflict)
    testing.expect_value(t, cursor, 2)
    testing.expect_value(t, mock.writes, 3)

    output, found := os.lookup_env("CONVERSATION_GITBACKUP_FIXTURE", context.allocator)
    if found {
        assert(os.make_directory_all(output) == nil)
        archive := fmt.aprintf("%s/archive", output)
        assert(os.make_directory_all(fmt.aprintf("%s/objects", archive)) == nil)
        for path, encoded in mock.files do assert(replace_file(archive, path, encoded))
        recovery := fmt.aprintf("format=conversation-images-v1\nperson_id=%s\nkey=%s\n", PERSON, base64.encode(key[:]))
        assert(replace_file(output, "recovery.key", bytes(recovery)))
    }
}

store_dpapi_fixture :: proc(directory, path: string, plain: []byte) -> bool {
    encoded, ok := provider.protect_data(plain)
    return ok && replace_file(directory, path, encoded)
}

store_cdat_fixture :: proc(directory, path: string, key, plain: []byte) -> bool {
    encoded, ok := data_seal(key, PERSON, "file", path, plain)
    return ok && replace_file(directory, path, encoded)
}

fixture_image :: proc(key: []byte, name: string, plain: []byte) -> []byte {
    nonce: [12]byte
    // Different known fixture paths get separate nonces under the fixture key.
    nonce[0] = byte(len(name))
    encoded := make([]byte, len(plain) + VAULT_OVERHEAD)
    copy(encoded, bytes(IMAGE_MAGIC))
    copy(encoded[5:], nonce[:])
    aad := bytes(fmt.aprintf("Conversation.image.v1\n%s\n%s", PERSON, name))
    end := len(encoded) - 16
    aead.seal(.AES_GCM_256, encoded[17:end], encoded[end:], key, nonce[:], aad, plain)
    return encoded
}

fixture_delta :: proc(cursor: i64, data: rawptr) -> string {
    mock := cast(^Fixture)data
    records: json.Array
    for id := cursor + 1; id <= mock.through; id += 1 {
        row := json.Object{"id" = json.Integer(id), "role" = json.String("user"),
                           "content" = json.String(fmt.aprintf("記録 %d %s", id, mock.attachment)),
                           "created_at" = json.String("2026-12-29T00:00:00Z")}
        event := json.Object{"table" = json.String("messages"), "op" = json.String("insert"), "row" = row}
        append(&records, json.Object{"cursor" = json.Integer(id), "events" = json.Array{event}})
    }
    person := json.Object{"id" = json.String(PERSON), "name" = json.String("青"), "profile" = json.String("落ち着いた会話"),
                          "source_sha256" = json.String(sha256(bytes(SOURCE)))}
    delta := json.Object{"format" = json.Integer(1), "from_cursor" = json.Integer(cursor), "through_cursor" = json.Integer(mock.through),
                         "person" = person, "has_more" = json.Boolean(false), "records" = records}
    response, err := json.marshal(delta)
    assert(err == nil)
    return string(response)
}

fixture_request :: proc(data: rawptr, method, path: string, body: []byte) -> Response {
    mock := cast(^Fixture)data
    context.allocator = mock.allocator
    mock.calls += 1
    if method == "GET" {
        if path == "/repos/owner/archive" {
            return fixture_response(200, json.Object{"id" = json.Integer(mock.repository_id), "default_branch" = json.String(mock.branch),
                                                    "private" = json.Boolean(mock.is_private), "full_name" = json.String("Owner/Archive")})
        }
        if path == "/repos/owner/archive/git/ref/heads/backup%2Fdata" {
            if mock.head == "" do return {409, nil}
            return fixture_response(200, json.Object{"object" = json.Object{"type" = json.String("commit"), "sha" = json.String(mock.head)}})
        }
        if path == "/repos/owner/archive/git/matching-refs/" do return {200, bytes("[]")}
        if strings.has_prefix(path, "/repos/owner/archive/git/commits/") {
            return fixture_response(200, json.Object{"parents" = json.Array{json.Object{"sha" = json.String(mock.parent)}}})
        }
        if path == fmt.aprintf("/repos/owner/archive/contents/archive.enc?ref=%s", mock.head) {
            encoded := mock.files["archive.enc"]
            return fixture_response(200, json.Object{"size" = json.Integer(len(encoded)), "encoding" = json.String("base64"),
                                                    "content" = json.String(base64.encode(encoded))})
        }
        return {404, nil}
    }
    request: json.Object
    assert(json.unmarshal(body, &request, .JSON) == nil)
    mock.writes += 1
    if method == "PUT" {
        assert(path == "/repos/owner/archive/contents/archive.enc" && mock.head == "" && string_value(request, "branch") == BRANCH)
        sealed, err := base64.decode(string_value(request, "content"))
        assert(err == nil && valid_envelope(sealed, DATA_MAGIC, MANIFEST_LIMIT))
        mock.files["archive.enc"] = sealed
        mock.head = INIT_HEAD
        return {201, nil}
    }
    assert(method == "POST" && path == "/graphql")
    input := child(child(request, "variables"), "input")
    assert(string_value(input, "expectedHeadOid") == mock.head)
    assert(string_value(child(input, "branch"), "branchName") == BRANCH)
    files, ok := child(input, "fileChanges")["additions"].(json.Array)
    assert(ok)
    for file in files {
        entry := file.(json.Object)
        path_in_repo := string_value(entry, "path")
        content, err := base64.decode(string_value(entry, "contents"))
        assert(err == nil)
        if path_in_repo == "format.json" {
            assert(string(content) == FORMAT_FILE)
        } else {
            assert(path_in_repo == "archive.enc" || strings.has_prefix(path_in_repo, "objects/"))
            assert(valid_envelope(content, DATA_MAGIC, DATA_LIMIT))
        }
        mock.files[path_in_repo] = content
    }
    mock.parent = mock.head
    mock.commit_count += 1
    mock.head = FIRST_HEAD if mock.commit_count == 1 else SECOND_HEAD
    if mock.lose_response {
        mock.lose_response = false
        return {}
    }
    commit := json.Object{"commit" = json.Object{"oid" = json.String(mock.head)}}
    return fixture_response(200, json.Object{"data" = json.Object{"createCommitOnBranch" = commit}})
}

fixture_response :: proc(status: int, payload: json.Object) -> Response {
    encoded, err := json.marshal(payload)
    assert(err == nil)
    return {status, encoded}
}
