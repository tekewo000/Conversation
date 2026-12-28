#+build windows
package main

import db "../core"
import "gitbackup"
import "core:crypto"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

@(test)
github_people_before_migration :: proc(t: ^testing.T) {
    root, open_err := os.make_directory_temp("", "conversation-no-github-*", context.allocator)
    assert(open_err == nil)
    defer delete(root)
    defer os.remove_all(root)
    host := Host{directory=root}
    ui := Desktop_State{host=&host}
    payload := gui_github_people(&ui, context.allocator)
    defer delete(payload)
    object: json.Object
    assert(json.unmarshal_string(payload, &object, .JSON, context.temp_allocator) == nil)
    people, array := object["people"].(json.Array)
    running, flag := object["running"].(bool)
    testing.expect(t, array && len(people) == 0 && flag && !running)
    testing.expect(t, !os.exists(fmt.tprintf("%s/people", root)))
    testing.expect(t, !strings.contains(payload, gitbackup.TOKEN_FILE))
    person :: "38aba190-9397-440a-89df-46d24c050002"
    assert(db.person_uuid_valid(person))
    synthesized := transmute([]byte)string("github_pat_never_sent_test")
    reply := gui_github_configure(&ui, person, synthesized, context.allocator)
    defer delete(reply)
    testing.expect(t, reply == GITHUB_UNKNOWN_PERSON && !os.exists(fmt.tprintf("%s/people", root)))
}

token_envelope_matches :: proc(path: string, token: []byte) -> bool {
    plain := load_secret(path)
    defer delete(plain)
    defer if len(plain) > 0 do crypto.zero_explicit(raw_data(plain), len(plain))
    return slice.equal(plain, token)
}

when #config(CONVERSATION_OFFLINE_TEST, false) {
    @(test)
    github_live_credential_rotation :: proc(t: ^testing.T) {
        root, open_err := os.make_directory_temp("", "conversation-live-github-*", context.allocator)
        assert(open_err == nil)
        defer delete(root)
        defer os.remove_all(root)
        error := seed_github_fixture(root)
        assert(error == "", error)
        testing.expect(t, seed_github_fixture(root) != "")
        host := Host{directory=root, backup_results=make(map[string]Backup_Response)}
        defer {
            for id in host.backup_results do delete(id)
            delete(host.backup_results)
        }
        ui := Desktop_State{host=&host}
        people := github_snapshot(&host, false)
        assert(people.error == "" && len(people.people) == 2)
        testing.expect(t, people.selected == GITHUB_FIXTURE_FIRST && !people.running)
        second := GITHUB_FIXTURE_SECOND
        target := person_dir(root, second)
        token_path := fmt.tprintf("%s/%s", target, gitbackup.TOKEN_FILE)
        valid := transmute([]byte)string(gitbackup.OFFLINE_TOKEN)
        denied := transmute([]byte)string("github_pat_OFFLINE_CONVERSATION_DENIED")
        replacement := transmute([]byte)string(gitbackup.OFFLINE_REPLACEMENT)
        testing.expect(t, configure_github_person(&host, "unknown", valid) == GITHUB_UNKNOWN_PERSON)
        testing.expect(t, configure_github_person(&host, second, denied) == github_credential_error(.Access))
        testing.expect(t, !os.exists(token_path))
        saved := gui_github_configure(&ui, second, valid, context.allocator)
        defer delete(saved)
        testing.expectf(t, saved == "", "%s", saved)
        testing.expect(t, !gitbackup.enabled(person_dir(root, GITHUB_FIXTURE_FIRST)))
        raw, raw_err := os.read_entire_file(token_path, context.temp_allocator)
        assert(raw_err == nil && len(raw) > 0)
        testing.expect(t, !strings.contains(string(raw), string(valid)))
        testing.expect(t, token_envelope_matches(token_path, valid))
        testing.expect(t, configure_github_person(&host, second, denied) == github_credential_error(.Access))
        retained, retained_err := os.read_entire_file(token_path, context.temp_allocator)
        testing.expect(t, retained_err == nil && slice.equal(raw, retained))

        stopped := gui_github_backup(&ui, second, context.allocator)
        defer delete(stopped)
        testing.expect(t, stopped != "")
        host.person_id = GITHUB_FIXTURE_FIRST
        assert(open_host_storage(&host, host.person_id))
        defer db.conversation_close()
        host.storage_ready, ui.running = true, true
        queued := gui_github_backup(&ui, second, context.allocator)
        defer delete(queued)
        state := backup_status(&host, target, second)
        testing.expect(t, queued == "" && state.running && state.status == "waiting")
        testing.expect(t, configure_github_person(&host, second, replacement) != "")
        host.replying = true
        _, pending := backup_person(&host, target, second)
        state = backup_status(&host, target, second)
        testing.expect(t, pending && state.running && state.status == "waiting" && host.storage_ready)
        host.replying = false
        backup_person(&host, target, second)
        state = backup_status(&host, target, second)
        testing.expectf(t, state.enabled && !state.running && state.status == "offline", "backup status %s", state.status)
        testing.expect(t, host.storage_ready && host.person_id == GITHUB_FIXTURE_FIRST)
        testing.expect(t, configure_github_person(&host, second, replacement) == "")
        testing.expect(t, token_envelope_matches(token_path, replacement))
        testing.expect(t, backup_status(&host, target, second).status == "ready")
    }
}
