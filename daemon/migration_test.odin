package main

import db "../core"
import "gitbackup"
import ws "transport"
import "core:crypto/hmac"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

TEST_PERSON :: "38aba190-9397-440a-89df-46d24c050002"
TEST_MIGRATION :: "97e2b4e7-0a90-4a90-89ef-8075a29c39ac"

Test_File :: struct {
    path: string,
    bytes: []byte,
}

upload_test_file :: proc(h: ^Host, file: Test_File) -> bool {
    for offset := 0; offset < len(file.bytes); offset += UPLOAD_CHUNK {
        through := min(offset+UPLOAD_CHUNK, len(file.bytes))
        request := Request{
            op="migration_chunk", person_id=TEST_PERSON, migration_id=TEST_MIGRATION,
            file=file.path, data=base64.encode(file.bytes[offset:through], allocator=context.temp_allocator),
            size=i64(len(file.bytes)), offset=i64(offset),
        }
        reply, err := migration_request(h, request)
        if err != "" || reply.offset != i64(through) || reply.file != file.path do return false
    }
    return true
}

@(test)
profile_migration_round_trip :: proc(t: ^testing.T) {
    root, err := os.make_directory_temp("", "conversation-migration-*", context.allocator)
    assert(err == nil)
    defer delete(root)
    defer os.remove_all(root)
    source := fmt.tprintf("%s/phone", root)
    assert(safe_directory(source))
    assert(open_storage(source), string(db.conversation_error()))
    defer db.conversation_close()
    markdown := "# Test Person\nThis is the source.\n"
    payload, json_err := json.marshal(struct {
        person_id, name, profile, source_md, source_sha256: string,
        seeds: []json.Object,
    }{TEST_PERSON, "Test Person", "test profile", markdown,
      sha256_hex(transmute([]byte)markdown), []json.Object{}}, allocator=context.temp_allocator)
    assert(json_err == nil && db.conversation_import_person(strings.clone_to_cstring(string(payload), context.temp_allocator)),
           string(db.conversation_error()))
    assert(db.conversation_add_message("user", "The dog is called Hachi.") == 1)
    assert(db.conversation_add_message("assistant", "I will remember that.") == 2)
    assert(db.conversation_add_note("meta", "this is a note") == 3)
    cursor := db.scalar("SELECT max(id) FROM archive_transactions")
    archived := strings.clone(string(db.conversation_archive_delta(0)), context.temp_allocator)
    assert(archived != "")
    db.conversation_close()

    assert(open_storage(root))
    assert(db.conversation_add_message("user", "PC original") == 1)
    h := Host{directory=root, storage_ready=true}
    defer delete(h.person_id)
    defer clear_manifest_cache(&h.upload_manifest)
    key: [32]byte
    for &b, i in key do b = byte(i+9)
    files := make([dynamic]Test_File, 0, 14, context.temp_allocator)
    meta: string = `{"display_name":"Handoff Label","repository":"owner/private","repository_id":49,"image_mode":true}`
    append(&files, Test_File{"meta.json", transmute([]byte)meta}, Test_File{"data-key.bin", key[:]},
           Test_File{"archive/0000000000000000.json", transmute([]byte)archived})
    media := make([]byte, UPLOAD_CHUNK+11, context.temp_allocator)
    media[0], media[len(media)-1] = byte(3), byte(211)
    media_file := fmt.tprintf("media/%s.txt", sha256_hex(media))
    profile: string = "test profile"
    state: string = `{"draft":"remember the park","attachments":"","profile_paused":"true"}`
    git: string = `{"repository_id":49,"repo":"owner/private","branch":"main","cursor":1,"head":"1111111111111111111111111111111111111111"}`
    for file in ([]Test_File{
        {"person.md", transmute([]byte)markdown},
        {"profile.md", transmute([]byte)profile},
        {"person.json", payload},
        {"state.json", transmute([]byte)state},
        {".git-sync.json", transmute([]byte)git},
        {media_file, media},
    }) {
        encrypted, ok := gitbackup.data_seal(key[:], TEST_PERSON, "file", file.path, file.bytes)
        assert(ok)
        append(&files, Test_File{file.path, encrypted})
    }
    defer for file in files[3:] do delete(file.bytes)
    entries := make([]Transfer_File, len(files), context.temp_allocator)
    for entry, i in files do entries[i] = {entry.path, sha256_hex(entry.bytes), i64(len(entry.bytes))}
    manifest, encode_err := json.marshal(Manifest{1, TEST_PERSON, cursor, 3, entries}, allocator=context.temp_allocator)
    assert(encode_err == nil)
    request := Request{op="migration_begin", person_id=TEST_PERSON, migration_id=TEST_MIGRATION, sha256=sha256_hex(manifest)}
    begun, begin_err := migration_request(&h, request)
    assert(begin_err == "" && begun.state == "uploading")
    assert(upload_test_file(&h, {"manifest.json", manifest}))
    for file in files do assert(upload_test_file(&h, file))
    // All data for a disconnected upload is durable and can be resent.
    assert(upload_test_file(&h, files[2]))
    test_chunk := Request{
        op="migration_chunk", person_id=TEST_PERSON, migration_id=TEST_MIGRATION,
        file="meta.json", data=base64.encode([]byte{1}, allocator=context.temp_allocator), size=1,
    }
    _, chunk_err := migration_request(&h, test_chunk)
    testing.expect(t, chunk_err != "")
    stage := incoming_dir(root, TEST_PERSON)
    chunk_path := fmt.tprintf("%s/0", upload_path(stage, files[2].path))
    stored, stored_err := os.read_entire_file(chunk_path, context.allocator)
    defer delete(stored)
    testing.expect(t, stored_err == nil && !strings.contains(string(stored), "The dog is called Hachi."))

    request.op = "migration_commit"
    _, premature := migration_request(&h, request)
    testing.expect(t, premature != "")
    request.op = "migration_prepare"
    prepared, prepare_err := migration_request(&h, request)
    assert(prepare_err == "", prepare_err)
    testing.expect(t, prepared.state == "prepared" && prepared.cursor == cursor &&
                      prepared.message_count == 3 && prepared.sha256 == request.sha256)
    testing.expect(t, db.conversation_message_count() == 1)
    testing.expect(t, profile_status(&h, TEST_PERSON).state == "prepared")
    request.op = "migration_commit"
    committed, commit_err := migration_request(&h, request)
    assert(commit_err == "", commit_err)
    testing.expect(t, committed.state == "active" && committed.display_name == "Handoff Label" &&
                      committed.repository_id == 49 && !committed.selected)
    repeat, repeat_err := migration_request(&h, request)
    testing.expect(t, repeat_err == "" && repeat.cursor == committed.cursor)
    request.op = "migration_abort"
    _, cancel_active := migration_request(&h, request)
    testing.expect(t, cancel_active != "")

    assert(activate_person(&h, TEST_PERSON) == "")
    testing.expect(t, scoped(&Call{host=&h,auth=.Mutual}, Request{person_id=TEST_PERSON}))
    testing.expect(t, !scoped(&Call{host=&h,auth=.Legacy}, Request{person_id=TEST_PERSON}))
    testing.expect(t, db.conversation_message_count() == 3 && last_user(3) == "")
    assert(db.conversation_load_window(0, 3))
    testing.expect(t, string(db.conversation_message_text(0)) == "The dog is called Hachi.")
    testing.expect(t, string(db.conversation_message_annotation(2)) == "meta")
    testing.expect(t, ws.history_json(-1) != "")

    active := person_dir(root, TEST_PERSON)
    draft, draft_err := draft_request(active, TEST_PERSON, Request{op="draft_get"})
    testing.expect(t, draft_err == "" && draft.draft == "remember the park" && draft.image_mode)
    updated, update_err := draft_request(active, TEST_PERSON, Request{op="draft_put", draft="new draft"})
    testing.expect(t, update_err == "" && updated.draft == "new draft")
    object, _, draft_ok := read_draft(active, TEST_PERSON, key[:])
    paused, _ := object["profile_paused"].(json.String)
    testing.expect(t, draft_ok && string(paused) == "true")
    original_git, original_err := os.read_entire_file(fmt.tprintf("%s/.git-sync.json", active), context.allocator)
    defer delete(original_git)
    testing.expect(t, original_err == nil && string(original_git) == string(files[7].bytes))
    first, asset_err := asset_request(active, TEST_PERSON, Request{op="asset_get", file=media_file})
    testing.expect(t, asset_err == "" && first.next == UPLOAD_CHUNK && !first.done)
    test_attachment_input(t, active, key[:])
    testing.expect(t, db.conversation_add_message("user", "PC owns the conversation now.") == 4)
    testing.expect(t, profile_status(&h, TEST_PERSON).message_count == 3 && profile_status(&h, TEST_PERSON).cursor == cursor)
    db.conversation_close()
    assert(open_host_storage(&h, TEST_PERSON))
    testing.expect(t, db.conversation_message_count() == 4 && last_user(4) == "PC owns the conversation now.")
}

test_attachment_input :: proc(t: ^testing.T, active: string, key: []byte) {
    text: string = "Attachment text imported with the message."
    text_path := fmt.tprintf("media/%s.txt", sha256_hex(transmute([]byte)text))
    pdf: string = "%PDF-1.7\nExample data\n%%EOF"
    pdf_path := fmt.tprintf("media/%s.pdf", sha256_hex(transmute([]byte)pdf))
    for file in ([]Test_File{{text_path, transmute([]byte)text}, {pdf_path, transmute([]byte)pdf}}) {
        encrypted, sealed := gitbackup.data_seal(key, TEST_PERSON, "file", file.path, file.bytes)
        defer delete(encrypted)
        assert(sealed)
        result, save_err := asset_request(active, TEST_PERSON, Request{
            op="asset_put", file=file.path, size=i64(len(encrypted)), sha256=sha256_hex(encrypted),
            data=base64.encode(encrypted, allocator=context.temp_allocator),
        })
        assert(save_err == "" && result.done, save_err)
    }
    send := fmt.tprintf("Read these. [Notes](attachment:%s) [Reference](attachment:%s)", text_path[6:], pdf_path[6:])
    parts, err := attachment_parts(active, TEST_PERSON, send)
    assert(err == "" && len(parts) == 5, err)
    heading, _ := parts[0].(json.Object)["text"].(json.String)
    input_text, _ := parts[2].(json.Object)["text"].(json.String)
    input_pdf, _ := parts[4].(json.Object)["file_data"].(json.String)
    testing.expect(t, string(heading) == "Read these." && string(input_text) == text &&
                      strings.has_prefix(string(input_pdf), "data:application/pdf;base64,"))
    missing := fmt.tprintf("[Lost](attachment:%s.pdf)", sha256_hex(transmute([]byte)send))
    _, rejected := attachment_parts(active, TEST_PERSON, missing)
    testing.expect(t, rejected != "")
    png: string = "\x89PNG\r\n\x1a\nTest example"
    object := attachment_content(Attachment_Ref{name="Portrait", file=fmt.tprintf("%s.png", sha256_hex(transmute([]byte)png))},
                                 transmute([]byte)png)
    image_url, _ := object["image_url"].(json.String)
    testing.expect(t, strings.has_prefix(string(image_url), "data:image/png;base64,"))
}

@(test)
bound_hmac_and_nonce_replay :: proc(t: ^testing.T) {
    root, err := os.make_directory_temp("", "conversation-pair-auth-*", context.allocator)
    assert(err == nil)
    defer delete(root)
    defer os.remove_all(root)
    seconds := time.to_unix_seconds(time.now())
    nonce := fmt.tprintf("%016x%s", seconds, "c45bcfa74bc3395114cb55410a5bc5fe8fcc90e936a9ae05")
    token := "97e2b4e7-0a90-4a90-89ef-8075a29c39ac"
    endpoint := "127.0.0.1:48650"
    input := fmt.tprintf("Conversation.pc.v1\nclient\n%s\n%s", nonce, endpoint)
    digest: [32]byte
    hmac.sum(.SHA256, digest[:], transmute([]byte)input, transmute([]byte)token)
    authorization := fmt.tprintf("Conversation %s:%s", nonce, string(hex.encode(digest[:], context.temp_allocator)))
    seen, stamp, reply := ws.proof(authorization, token, endpoint)
    testing.expect(t, seen == nonce && stamp == seconds && len(reply) == 64)
    _, _, wrong := ws.proof(authorization, token, "127.0.0.1:48651")
    testing.expect(t, wrong == "")
    our := Host{directory=root}
    restarted := Host{directory=root}
    testing.expect(t, consume_nonce(nonce, seconds, &our))
    testing.expect(t, !consume_nonce(nonce, seconds, &restarted))
    testing.expect(t, !consume_nonce(nonce, seconds-NONCE_WINDOW-1, &restarted))
}
