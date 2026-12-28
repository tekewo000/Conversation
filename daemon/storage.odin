package main

import db "../core"
import "provider"
import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"
import win "core:sys/windows"

// Only one process may perform the non-transactional parts of a turn or
// initialize credentials for this data directory at a time.
lock_directory :: proc(dir: string) -> win.HANDLE {
    name := win.utf8_to_wstring(fmt.tprintf("%s/host.lock", dir))
    return win.CreateFileW(name, win.GENERIC_WRITE, 0, nil, win.OPEN_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
}

store_secret :: proc(path: string, secret: []byte) -> bool {
    encrypted, ok := provider.protect_data(secret)
    if !ok do return false
    defer delete(encrypted)
    file, err := os.open(path, {.Write, .Create, .Excl, .Sync})
    if err != nil do return false
    defer os.close(file)
    n, write_err := os.write(file, encrypted)
    return write_err == nil && n == len(encrypted)
}

load_secret :: proc(path: string) -> []byte {
    data, err := os.read_entire_file(path, context.allocator)
    if err != nil do return nil
    defer delete(data)
    value, ok := provider.unprotect_data(data)
    if !ok do return nil
    return value
}

// Windows rename without REPLACE_EXISTING publishes a completed file or
// directory without overwriting any previous migration.
move_storage :: proc(from, to: string, replace := false) -> bool {
    flags := win.MOVEFILE_WRITE_THROUGH
    if replace do flags |= win.MOVEFILE_REPLACE_EXISTING
    return bool(win.MoveFileExW(win.utf8_to_wstring(from), win.utf8_to_wstring(to), flags))
}

safe_directory :: proc(path: string) -> bool {
    attrs := win.GetFileAttributesW(win.utf8_to_wstring(path))
    if attrs == win.INVALID_FILE_ATTRIBUTES {
        if os.mkdir(path) != nil do return false
        attrs = win.GetFileAttributesW(win.utf8_to_wstring(path))
    }
    return attrs != win.INVALID_FILE_ATTRIBUTES &&
           attrs & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) == win.FILE_ATTRIBUTE_DIRECTORY
}

safe_file :: proc(path: string) -> bool {
    attrs := win.GetFileAttributesW(win.utf8_to_wstring(path))
    return attrs != win.INVALID_FILE_ATTRIBUTES && attrs & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) == 0
}

write_atomic :: proc(path: string, data: []byte, secret := false, replace := false) -> bool {
    pending := fmt.tprintf("%s.pending", path)
    if safe_file(pending) && os.remove(pending) != nil do return false
    defer os.remove(pending)
    if secret {
        if !store_secret(pending, data) do return false
    } else {
        file, err := os.open(pending, {.Write, .Create, .Excl, .Sync})
        if err != nil do return false
        n, write_err := os.write(file, data)
        close_err := os.close(file)
        if write_err != nil || n != len(data) || close_err != nil do return false
    }
    return move_storage(pending, path, replace)
}

store_exact :: proc(path: string, data: []byte, secret := false) -> bool {
    if !os.exists(path) do return write_atomic(path, data, secret)
    if !safe_file(path) do return false
    previous: []byte
    if secret {
        previous = load_secret(path)
    } else {
        previous, _ = os.read_entire_file(path, context.allocator)
    }
    defer delete(previous)
    defer if secret && len(previous) > 0 do crypto.zero_explicit(raw_data(previous), len(previous))
    return len(previous) == len(data) && crypto.compare_constant_time(previous, data) == 1
}

open_encrypted :: proc(dir: string, create: bool) -> db.SQLite {
    when #config(CONVERSATION_PC_CIPHER, false) {
        key_path := fmt.tprintf("%s/database.dpapi", dir)
        path := fmt.ctprintf("%s/conversation.sqlite3", dir)
        if !os.exists(key_path) {
            if !create || os.exists(string(path)) do return nil
            key: [32]byte
            crypto.rand_bytes(key[:])
            defer crypto.zero_explicit(&key, size_of(key))
            if !write_atomic(key_path, key[:], true) do return nil
        }
        if !safe_file(key_path) || (os.exists(string(path)) && !safe_file(string(path))) do return nil
        key := load_secret(key_path)
        defer delete(key)
        if len(key) != 32 do return nil
        defer crypto.zero_explicit(raw_data(key), len(key))
        handle: db.SQLite
        if db.sqlite3_open_v2(path, &handle, 6 if create else 1, nil) != 0 {
            if handle != nil do db.sqlite3_close(handle)
            return nil
        }
        cipher := db.sqlite3mc_cipher_index("sqlcipher")
        if cipher <= 0 || db.sqlite3mc_config(handle, "cipher", cipher) != cipher ||
           db.sqlite3_key(handle, raw_data(key), i32(len(key))) != 0 {
            db.sqlite3_close(handle)
            return nil
        }
        return handle
    } else {
        return nil
    }
}

open_storage :: proc(dir: string) -> bool {
    handle := open_encrypted(dir, true)
    // Initialization takes ownership even on a failed schema/key check.
    return handle != nil && db.conversation_init_database(strings.clone_to_cstring(dir, context.temp_allocator), rawptr(handle))
}
