#+feature dynamic-literals
package gitbackup

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:strings"

Response :: struct { status: int, body: []byte }
Request :: proc(data: rawptr, method, path: string, body: []byte) -> Response
Transport :: struct { request: Request, data: rawptr }

Repository :: struct { name, branch: string, id: i64 }
Remote :: struct { head: string, manifest: json.Object }
Failure :: enum { None, Conflict, Remote, Local }

sync :: proc(transport: Transport, key: []byte, person: string, meta: Metadata, prior: State, batch: ^Batch) -> (State, Status) {
    repository, failure := verify_repository(transport, meta.repository)
    if failure != .None do return {}, failed_status(failure)
    if repository.id != meta.repository_id || (prior.repository_id != 0 &&
       (prior.repository_id != repository.id || prior.repo != repository.name || prior.branch != repository.branch)) {
        return {}, .Conflict
    }
    remote, remote_failure := read_remote(transport, repository, key, person)
    if remote_failure != .None do return {}, failed_status(remote_failure)
    if remote.head == "" {
        if prior.head != "" || batch.from != 0 do return {}, .Conflict
        if !verify_empty(transport, repository) do return {}, .Conflict
        init_failure := bootstrap(transport, repository, key, person)
        if init_failure == .Conflict || init_failure == .Local do return {}, failed_status(init_failure)
        remote, remote_failure = read_remote(transport, repository, key, person)
        if remote_failure != .None do return {}, failed_status(remote_failure)
        if remote.head == "" do return {}, .Remote_Error
    }
    if remote.manifest == nil {
        if (prior.head != "" && prior.head != remote.head) || prior.cursor != 0 do return {}, .Conflict
        remote.manifest = marker(person, repository.id)
    }
    complete, cursor, owned := owner(remote, person, repository.id)
    if !owned do return {}, .Conflict
    if remote.head != prior.head {
        if complete && matches_replay(transport, repository, remote, batch, prior.head) {
            return result(repository, remote.head, cursor), .Recovered
        }
        if complete || prior.head != "" || prior.cursor != 0 do return {}, .Conflict
    }
    if cursor != prior.cursor || batch.from != cursor || (!complete && cursor != 0) do return {}, .Conflict
    if complete && batch.from == batch.through && same_content(remote.manifest, batch.manifest) {
        return result(repository, remote.head, cursor), .Unchanged
    }
    batch.manifest["previous_head"] = json.String(remote.head)
    entries, _ := remote.manifest["files"].(json.Object)
    additions, ok := encode_archive(key, person, batch, entries)
    if !ok do return {}, .Local_Error
    request := json.Object{
        "query" = json.String("mutation($input:CreateCommitOnBranchInput!){createCommitOnBranch(input:$input){commit{oid}}}"),
        "variables" = json.Object{"input" = json.Object{
            "branch" = json.Object{"repositoryNameWithOwner" = json.String(repository.name), "branchName" = json.String(repository.branch)},
            "expectedHeadOid" = json.String(remote.head),
            "message" = json.Object{"headline" = json.String("Save encrypted data")},
            "fileChanges" = json.Object{"additions" = additions},
        }},
    }
    current, check_failure := verify_repository(transport, repository.name)
    if check_failure != .None do return {}, failed_status(check_failure)
    if current != repository do return {}, .Conflict
    response, response_ok := response_object(json_request(transport, "POST", "/graphql", request), 200)
    if response_ok && "errors" not_in response {
        data := child(response, "data")
        head := string_value(child(child(data, "createCommitOnBranch"), "commit"), "oid")
        if valid_oid(head) && head != remote.head do return result(repository, head, batch.through), .Synced
    }
    // A successful write can outlive its HTTP response or local state-file update.
    check, verify_failure := read_remote(transport, repository, key, person)
    if verify_failure != .None do return {}, failed_status(verify_failure)
    _, check_cursor, owned_after := owner(check, person, repository.id)
    if owned_after && matches_replay(transport, repository, check, batch, remote.head) {
        return result(repository, check.head, check_cursor), .Recovered
    }
    if check.head != remote.head do return {}, .Conflict
    return {}, .Remote_Error
}

verify_repository :: proc(transport: Transport, name: string) -> (Repository, Failure) {
    if !valid_repository(name) do return {}, .Local
    response, ok := response_object(transport.request(transport.data, "GET", fmt.aprintf("/repos/%s", name), nil), 200)
    if !ok do return {}, .Remote
    return parse_repository(response, name)
}

parse_repository :: proc(response: json.Object, name: string) -> (Repository, Failure) {
    private, private_ok := response["private"].(json.Boolean)
    id, id_ok := integer_value(response, "id")
    branch := string_value(response, "default_branch")
    canonical := strings.to_lower(string_value(response, "full_name"))
    if !private_ok || !private || canonical != name || !id_ok || id <= 0 || !valid_branch(branch) do return {}, .Conflict
    return {name, branch, id}, .None
}

read_remote :: proc(transport: Transport, repo: Repository, key: []byte, person: string) -> (Remote, Failure) {
    path := fmt.aprintf("/repos/%s/git/ref/heads/%s", repo.name, url_component(repo.branch))
    response := transport.request(transport.data, "GET", path, nil)
    if response.status == 404 || response.status == 409 do return {}, .None
    ref, ok := response_object(response, 200)
    if !ok do return {}, .Remote
    target := child(ref, "object")
    head := string_value(target, "sha")
    if !valid_oid(head) || string_value(target, "type") != "commit" do return {}, .Remote
    encoded, state := remote_content(transport, repo, "archive.enc", head, MANIFEST_LIMIT + VAULT_OVERHEAD)
    if state == .Present {
        plain, authenticated := data_open(key, person, "backup", "archive.json", encoded)
        if !authenticated do return {}, .Conflict
        manifest: json.Object
        if json.unmarshal(plain, &manifest, .JSON) != nil do return {}, .Conflict
        return {head, manifest}, .None
    }
    if state == .Error do return {}, .Remote

    // An archive can extend a validated Android historical migration commit.
    proof, proof_result := remote_content(transport, repo, "history/complete.enc", head, 65536)
    if proof_result == .Error do return {}, .Remote
    commit, commit_ok := read_commit(transport, repo, head)
    if !commit_ok do return {}, .Remote
    if proof_result == .Present {
        status := verify_migration(transport, repo, key, person, head, commit, proof)
        return {head, nil}, status
    }
    tree := string_value(child(commit, "tree"), "sha")
    if !valid_oid(tree) do return {}, .Remote
    if tree == "4b825dc642cb6eb9a060e54bf8d69288fbee4904" do return {head, nil}, .None
    tree_path := fmt.aprintf("/repos/%s/git/trees/%s", repo.name, tree)
    info, tree_ok := response_object(transport.request(transport.data, "GET", tree_path, nil), 200)
    if !tree_ok do return {}, .Remote
    truncated, truncated_ok := info["truncated"].(json.Boolean)
    files, files_ok := info["tree"].(json.Array)
    if !truncated_ok || truncated || !files_ok || len(files) != 0 do return {}, .Conflict
    return {head, nil}, .None
}

verify_migration :: proc(transport: Transport, repo: Repository, key: []byte, person, head: string,
                         commit: json.Object, encrypted: []byte) -> Failure {
    raw, authenticated := data_open(key, person, "history", "complete", encrypted)
    proof: json.Object
    if !authenticated || json.unmarshal(raw, &proof, .JSON) != nil do return .Conflict
    verified, _ := proof["verified"].(json.Boolean)
    repo_id, _ := integer_value(proof, "repository_id")
    parent := string_value(proof, "history_head")
    if string_value(proof, "format") != "conversation-git-migration-v1" || !verified ||
       string_value(proof, "person_id") != person || repo_id != repo.id || string_value(proof, "repository") != repo.name ||
       !valid_oid(parent) || !only_parent(commit, parent) {
        return .Conflict
    }
    index, state := remote_content(transport, repo, "history/index.enc", head, DATA_LIMIT + VAULT_OVERHEAD)
    if state == .Error do return .Remote
    if state != .Present || sha256(index) != string_value(proof, "index_sha256") do return .Conflict
    return .None
}

Content_State :: enum { Present, Missing, Error }

remote_content :: proc(transport: Transport, repository: Repository, logical_path, head: string, limit: int) -> ([]byte, Content_State) {
    path := fmt.aprintf("/repos/%s/contents/%s?ref=%s", repository.name, logical_path, head)
    response := transport.request(transport.data, "GET", path, nil)
    if response.status == 404 do return nil, .Missing
    payload, ok := response_object(response, 200)
    size, size_ok := integer_value(payload, "size")
    if !ok || !size_ok || size < 0 || size > i64(limit) || string_value(payload, "encoding") != "base64" do return nil, .Error
    text := string_value(payload, "content")
    clean := make([dynamic]byte, 0, len(text))
    // GitHub line-wraps base64 content.
    for i in 0..<len(text) {
        if text[i] != '\n' && text[i] != '\r' {
            append(&clean, text[i])
        }
    }
    decoded, err := base64.decode(string(clean[:]))
    if err != nil || i64(len(decoded)) != size do return nil, .Error
    return decoded, .Present
}

verify_empty :: proc(transport: Transport, repository: Repository) -> bool {
    path := fmt.aprintf("/repos/%s/git/matching-refs/", repository.name)
    response := transport.request(transport.data, "GET", path, nil)
    if response.status == 200 {
        refs, err := json.parse(response.body, .JSON, true)
        items, ok := refs.(json.Array)
        return err == .None && ok && len(items) == 0
    }
    if response.status != 409 do return false
    split := strings.index_byte(repository.name, '/')
    query := json.Object{
        "query" = json.String("query($owner:String!,$name:String!){repository(owner:$owner,name:$name){isEmpty}}"),
        "variables" = json.Object{"owner" = json.String(repository.name[:split]), "name" = json.String(repository.name[split + 1:])},
    }
    result, ok := response_object(json_request(transport, "POST", "/graphql", query), 200)
    empty, _ := child(child(result, "data"), "repository")["isEmpty"].(json.Boolean)
    return ok && "errors" not_in result && empty
}

bootstrap :: proc(transport: Transport, repo: Repository, key: []byte, person: string) -> Failure {
    current, failure := verify_repository(transport, repo.name)
    if failure != .None do return failure
    if current != repo do return .Conflict
    encrypted, sealed := data_seal(key, person, "backup", "archive.json", canonical_line(marker(person, repo.id)))
    if !sealed do return .Local
    request := json.Object{"message" = json.String("Initialize person archive"), "branch" = json.String(repo.branch),
                           "content" = json.String(base64.encode(encrypted))}
    path := fmt.aprintf("/repos/%s/contents/archive.enc", repo.name)
    if json_request(transport, "PUT", path, request).status != 201 do return .Remote
    return .None
}

owner :: proc(remote: Remote, person: string, repo_id: i64) -> (bool, i64, bool) {
    id, id_ok := integer_value(remote.manifest, "repository_id")
    cursor, cursor_ok := integer_value(remote.manifest, "cursor")
    complete, complete_ok := remote.manifest["complete"].(json.Boolean)
    ok := remote.head != "" && string_value(remote.manifest, "format") == ARCHIVE_FORMAT &&
          string_value(remote.manifest, "person_id") == person && id_ok && id == repo_id && cursor_ok && cursor >= 0 && complete_ok
    return complete, cursor, ok
}

matches_replay :: proc(transport: Transport, repository: Repository, remote: Remote, batch: ^Batch, prior_head: string) -> bool {
    complete, _ := remote.manifest["complete"].(json.Boolean)
    if !complete do return false
    cursor, _ := integer_value(remote.manifest, "cursor")
    latest := child(remote.manifest, "latest_batch")
    from, from_ok := integer_value(latest, "from_cursor")
    through, through_ok := integer_value(latest, "through_cursor")
    if !from_ok || !through_ok || from != batch.from || through != cursor || cursor < from || cursor > batch.through do return false
    same_batch := cursor == batch.through && same_content(remote.manifest, batch.manifest) &&
                  same_hash(latest, child(batch.manifest, "latest_batch"), "sha256")
    if !same_batch {
        if cursor == from || cursor == batch.through || !same_hash(remote.manifest, batch.manifest, "source_sha256") do return false
        end := batch.ends[int(cursor - from - 1)]
        if sha256(batch.journal[:end]) != string_value(latest, "records_sha256") do return false
    }
    parent := string_value(remote.manifest, "previous_head")
    if !valid_oid(parent) || (prior_head != "" && prior_head != parent) do return false
    commit, ok := read_commit(transport, repository, remote.head)
    return ok && only_parent(commit, parent)
}

same_content :: proc(left, right: json.Object) -> bool {
    return same_hash(left, right, "source_sha256") && same_hash(left, right, "persona_sha256")
}

same_hash :: proc(left, right: json.Object, name: string) -> bool {
    digest := string_value(left, name)
    return digest != "" && digest == string_value(right, name)
}

read_commit :: proc(transport: Transport, repo: Repository, head: string) -> (json.Object, bool) {
    path := fmt.aprintf("/repos/%s/git/commits/%s", repo.name, head)
    return response_object(transport.request(transport.data, "GET", path, nil), 200)
}

only_parent :: proc(commit: json.Object, expected: string) -> bool {
    parents, ok := commit["parents"].(json.Array)
    if !ok || len(parents) != 1 do return false
    parent, _ := parents[0].(json.Object)
    return string_value(parent, "sha") == expected
}

json_request :: proc(transport: Transport, method, path: string, request: json.Object) -> Response {
    body, err := json.marshal(request)
    if err != nil || len(body) > 64 * 1024 * 1024 do return {}
    return transport.request(transport.data, method, path, body)
}

response_object :: proc(response: Response, expected: int) -> (json.Object, bool) {
    if response.status != expected do return nil, false
    object: json.Object
    ok := json.unmarshal(response.body, &object, .JSON) == nil
    return object, ok && object != nil
}

child :: proc(object: json.Object, name: string) -> json.Object {
    value, _ := object[name].(json.Object)
    return value
}

result :: proc(repo: Repository, head: string, cursor: i64) -> State {
    return {head, cursor, repo.id, repo.name, repo.branch}
}

failed_status :: proc(failure: Failure) -> Status {
    switch failure {
    case .None, .Remote: return .Remote_Error
    case .Conflict: return .Conflict
    case .Local: return .Local_Error
    }
    return .Remote_Error
}

url_component :: proc(value: string) -> string {
    result := strings.builder_make()
    for i in 0..<len(value) {
        c := value[i]
        if ascii_alnum(c) || c == '-' || c == '_' || c == '.' || c == '~' {
            strings.write_byte(&result, c)
        } else {
            alphabet := "0123456789ABCDEF"
            strings.write_byte(&result, '%')
            strings.write_byte(&result, alphabet[c >> 4])
            strings.write_byte(&result, alphabet[c & 15])
        }
    }
    return strings.to_string(result)
}
