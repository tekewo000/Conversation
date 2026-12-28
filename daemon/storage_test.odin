package main

import db "../core"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
listen_policy :: proc(t: ^testing.T) {
    for value in ([]string{"127.0.0.1:0", "100.64.0.1:48650", "100.127.255.254:1"}) {
        _, allowed := allowed_endpoint(value)
        testing.expect(t, allowed, value)
    }
    for value in ([]string{"0.0.0.0:0", "100.63.255.255:443", "100.128.0.1:80", "192.168.0.10:80", "[::]:8888", "127.0.0.1:65536"}) {
        _, allowed := allowed_endpoint(value)
        testing.expect(t, !allowed, value)
    }
}

@(test)
storage_roundtrip :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "conversation-pc-*", context.allocator)
    assert(err == nil)
    defer delete(dir)
    defer os.remove_all(dir)
    assert(open_storage(dir), string(db.conversation_error()))
    defer db.conversation_close()
    assert(db.conversation_add_message("user", "test-secret-1234") == 1)
    db.conversation_close()
    path := fmt.tprintf("%s/conversation.sqlite3", dir)
    data, read_err := os.read_entire_file(path, context.allocator)
    defer delete(data)
    testing.expect(t, read_err == nil && len(data) >= 4096)
    testing.expect(t, !strings.has_prefix(string(data), "SQLite format") && !strings.contains(string(data), "test-secret-1234"))
    assert(open_storage(dir), string(db.conversation_error()))
    testing.expect(t, string(db.conversation_message_text(0)) == "test-secret-1234")
    db.conversation_close()
    key := fmt.tprintf("%s/database.dpapi", dir)
    assert(os.remove(key) == nil)
    testing.expect(t, !open_storage(dir) && !os.exists(key))
    testing.expect(t, store_secret(key, make([]byte, 32, context.temp_allocator)))
    testing.expect(t, !open_storage(dir))
}
