#+build windows
package updater

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import win "core:sys/windows"
import "core:time"
import "core:unicode/utf8"

CACHE_CORRUPT :: "The staged Windows package does not match the verified release."

@(private)
safe_path :: proc(path: string, directory: bool) -> bool {
    if !os.is_absolute_path(path) || strings.contains_rune(path, 0) do return false
    attrs := win.GetFileAttributesW(win.utf8_to_wstring(path))
    return attrs != win.INVALID_FILE_ATTRIBUTES && attrs & win.FILE_ATTRIBUTE_REPARSE_POINT == 0 &&
           (attrs & win.FILE_ATTRIBUTE_DIRECTORY != 0) == directory
}

@(private)
read_local :: proc(path: string, limit: int) -> ([]byte, bool) {
    if !safe_path(path, false) do return nil, false
    file, err := os.open(path)
    if err != nil do return nil, false
    defer os.close(file)
    size, size_err := os.file_size(file)
    if size_err != nil || size <= 0 || size > i64(limit) do return nil, false
    bytes := make([]byte, int(size)+1, context.temp_allocator)
    count, read_err := os.read(file, bytes)
    return bytes[:count], count == int(size) && (read_err == nil || read_err == .EOF)
}

@(private)
xml_value :: proc(body, name: string) -> string {
    start := fmt.tprintf("<%s>", name)
    end := fmt.tprintf("</%s>", name)
    offset := strings.index(body, start)
    if offset < 0 do return ""
    remaining := body[offset+len(start):]
    offset = strings.index(remaining, end)
    return strings.trim_space(remaining[:offset]) if offset >= 0 else ""
}

@(private)
inspect_installation :: proc(executable: string) -> (Installation, bool) {
    name := os.base(executable)
    current := os.dir(executable)
    if !strings.equal_fold(os.base(current), "current") ||
       (!strings.equal_fold(name, "Conversation.exe") && !strings.equal_fold(name, "conversationd.exe")) ||
       !safe_path(executable, false) || !safe_path(current, true) {
        return {}, false
    }
    root := os.dir(current)
    packages := fmt.tprintf("%s\\packages", root)
    application := fmt.tprintf("%s\\Conversation.exe", current)
    updater := fmt.tprintf("%s\\Update.exe", root)
    if !safe_path(root, true) || !safe_path(packages, true) || !safe_path(application, false) || !safe_path(updater, false) {
        return {}, false
    }
    if os.exists(fmt.tprintf("%s\\.portable", root)) && fixture_directory() == "" do return {}, false
    nuspec, ok := read_local(fmt.tprintf("%s\\sq.version", current), 65536)
    if !ok || xml_value(string(nuspec), "id") != PACKAGE_ID do return {}, false
    installed_version := xml_value(string(nuspec), "version")
    if installed_version != version() do return {}, false
    return {root, packages, updater, executable, installed_version}, true
}

// The caller owns the returned installation and releases it with destroy_installation.
installation :: proc() -> (Installation, bool) {
    executable, err := os.get_executable_path(context.temp_allocator)
    if err != nil do return {}, false
    found, valid := inspect_installation(executable)
    if !valid do return {}, false
    return {
        strings.clone(found.root), strings.clone(found.packages), strings.clone(found.updater),
        strings.clone(found.executable), strings.clone(found.version),
    }, true
}

destroy_installation :: proc(installed: Installation) {
    delete(installed.root)
    delete(installed.packages)
    delete(installed.updater)
    delete(installed.executable)
    delete(installed.version)
}

@(private)
validate_installation :: proc(installed: Installation) -> bool {
    executable, err := os.get_executable_path(context.temp_allocator)
    if err != nil do return false
    current, valid := inspect_installation(executable)
    return valid && current == installed
}

@(private)
fixture_directory :: proc() -> string {
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        folder := os.get_env("CONVERSATION_PC_UPDATE_FIXTURE", context.temp_allocator)
        if safe_path(folder, true) do return folder
    }
    return ""
}

@(private)
check_fixture :: proc(folder, current: string) -> (Offer, string) {
    key_text, key_read := read_local(fmt.tprintf("%s\\public_key.hex", folder), 256)
    manifest, manifest_read := read_local(fmt.tprintf("%s\\%s", folder, MANIFEST_NAME), MANIFEST_LIMIT)
    signature, signature_read := read_local(fmt.tprintf("%s\\%s", folder, SIGNATURE_NAME), 64)
    key, valid := public_key(string(key_text))
    if !key_read || !manifest_read || !signature_read || !valid do return {}, "The offline Windows update fixture is incomplete."
    verified, err := verify_manifest(manifest, signature, key, "", "", 0)
    if err != "" do return {}, err
    if !version_is_newer(verified.version, current) do return {}, ""
    return offer_from_manifest(verified, ""), ""
}

@(private)
destination_path :: proc(installed: Installation, offer: Offer) -> string {
    if !version_is_newer(offer.version, installed.version) || offer.file_name != package_name(offer.version) ||
       !lower_hex(offer.sha256, 64) || offer.size <= 0 || offer.size > PACKAGE_LIMIT {
        return ""
    }
    return fmt.tprintf("%s\\%s", installed.packages, offer.file_name)
}

@(private)
digest_matches :: proc(hash: ^sha2.Context_256, expected: string) -> bool {
    digest: [32]byte
    sha2.final(hash, digest[:])
    return string(hex.encode(digest[:], context.temp_allocator)) == expected
}

// A verified handle denies writes or replacement until the caller closes it.
@(private)
open_staged_package :: proc(path: string, offer: Offer, op: Operation) -> (handle: win.HANDLE, err: string) {
    handle = win.INVALID_HANDLE_VALUE
    if !safe_path(path, false) do return handle, "Could not find the staged Windows package."
    opened := win.CreateFileW(win.utf8_to_wstring(path), win.GENERIC_READ, win.FILE_SHARE_READ, nil, win.OPEN_EXISTING,
                              win.FILE_FLAG_OPEN_REPARSE_POINT | win.FILE_FLAG_SEQUENTIAL_SCAN, nil)
    if opened == win.INVALID_HANDLE_VALUE do return handle, "Could not read the staged Windows package."
    defer if handle == win.INVALID_HANDLE_VALUE do win.CloseHandle(opened)
    file_size: win.LARGE_INTEGER
    if !win.GetFileSizeEx(opened, &file_size) do return handle, "Could not read the staged Windows package."
    if i64(file_size) != offer.size do return handle, CACHE_CORRUPT
    size := i64(file_size)
    hash: sha2.Context_256
    sha2.init_256(&hash)
    buffer: [64*1024]byte
    total: i64
    for total < size {
        if cancel_err := operation_error(op); cancel_err != "" do return handle, cancel_err
        count: u32
        if !win.ReadFile(opened, raw_data(buffer[:]), u32(min(i64(len(buffer)), size-total)), &count, nil) || count == 0 {
            return handle, "Could not read the staged Windows package."
        }
        total += i64(count)
        sha2.update(&hash, buffer[:count])
    }
    if !digest_matches(&hash, offer.sha256) do return handle, CACHE_CORRUPT
    return opened, ""
}

@(private)
Package_Source :: struct {
    http: Http_Exchange,
    file: ^os.File,
}

@(private)
open_package :: proc(offer: Offer, op: Operation) -> (Package_Source, string) {
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        folder := fixture_directory()
        if folder == "" || offer.url != "" do return {}, "Could not find the offline Windows update fixture."
        path := fmt.tprintf("%s\\%s", folder, offer.file_name)
        if !safe_path(path, false) do return {}, "Could not find the offline Windows package."
        file, err := os.open(path)
        if err != nil do return {}, "Could not open the offline Windows package."
        return {file=file}, ""
    } else {
        if offer.url != asset_url(offer.version, offer.file_name) do return {}, "Windows update rejected an unexpected package address."
        http, err := open_remote(offer.url, false, op)
        return {http=http}, err
    }
}

@(private)
read_package :: proc(source: Package_Source, buffer: []byte, op: Operation) -> (int, string) {
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        if err := operation_error(op); err != "" do return 0, err
        count, err := os.read(source.file, buffer)
        return count, "" if err == nil || err == .EOF else "Could not read the offline Windows package."
    } else {
        return read_http(source.http, buffer, op)
    }
}

@(private)
cache_status :: proc(path: string, offer: Offer, op: Operation) -> (ready: bool, err: string) {
    attrs := win.GetFileAttributesW(win.utf8_to_wstring(path))
    if attrs == win.INVALID_FILE_ATTRIBUTES {
        failure := win.GetLastError()
        if failure == win.ERROR_FILE_NOT_FOUND do return false, ""
        return false, "Could not inspect the cached Windows package."
    }
    if attrs & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
        return false, "The cached Windows package path is invalid."
    }
    file, error := open_staged_package(path, offer, op)
    if error != "" do return false, error
    win.CloseHandle(file)
    return true, ""
}

// The returned path is owned by the caller. An existing package is reused only after verification.
stage :: proc(installed: Installation, offer: Offer, cancel: Cancel = nil, data: rawptr = nil) -> (string, string) {
    if !validate_installation(installed) do return "", "Install Conversation with the Windows Setup first."
    destination := destination_path(installed, offer)
    if destination == "" do return "", "This Windows release cannot update the current installation."
    op := Operation{cancel, data, time.tick_now(), 8*time.Minute}
    return stage_package(installed.packages, destination, offer, op)
}

@(private)
stage_package :: proc(packages, destination: string, offer: Offer, op: Operation) -> (string, string) {
    if err := operation_error(op); err != "" do return "", err
    cached, cache_err := cache_status(destination, offer, op)
    if cached do return strings.clone(destination), ""
    if cache_err != "" && cache_err != CACHE_CORRUPT do return "", cache_err
    source, source_err := open_package(offer, op)
    if source_err != "" do return "", source_err
    defer if source.file != nil { os.close(source.file) } else { close_http(source.http) }

    output, create_err := os.create_temp_file(packages, "conversation-update-*.partial")
    WRITE_ERROR :: "Could not save the Windows update in the installation."
    if create_err != nil do return "", WRITE_ERROR
    partial := strings.clone(os.name(output), context.temp_allocator)
    defer os.remove(partial)
    defer if output != nil do os.close(output)
    hash: sha2.Context_256
    sha2.init_256(&hash)
    buffer: [64*1024]byte
    received: i64
    CORRUPT :: "Windows update package size or SHA-256 does not match the verified release."
    for {
        count, read_err := read_package(source, buffer[:], op)
        if read_err != "" do return "", read_err
        if count == 0 do break
        received += i64(count)
        if received > offer.size do return "", CORRUPT
        written, write_err := os.write(output, buffer[:count])
        if write_err != nil || written != count do return "", WRITE_ERROR
        sha2.update(&hash, buffer[:count])
    }
    if received != offer.size || !digest_matches(&hash, offer.sha256) do return "", CORRUPT
    if os.flush(output) != nil do return "", WRITE_ERROR
    close_err := os.close(output)
    output = nil
    if close_err != nil do return "", WRITE_ERROR
    if err := operation_error(op); err != "" do return "", err
    if !safe_path(packages, true) do return "", WRITE_ERROR
    // Inspect again before publication. A concurrently completed download can be reused.
    cached, cache_err = cache_status(destination, offer, op)
    if cached do return strings.clone(destination), ""
    if cache_err != "" && cache_err != CACHE_CORRUPT do return "", cache_err
    flags := win.MOVEFILE_WRITE_THROUGH
    if cache_err == CACHE_CORRUPT do flags |= win.MOVEFILE_REPLACE_EXISTING
    if !win.MoveFileExW(win.utf8_to_wstring(partial), win.utf8_to_wstring(destination), flags) {
        cached, cache_err = cache_status(destination, offer, op)
        if !cached do return "", cache_err if cache_err != "" else WRITE_ERROR
    }
    return strings.clone(destination), ""
}

@(private)
append_windows_argument :: proc(command: ^strings.Builder, value: string) {
    strings.write_byte(command, '"')
    slashes := 0
    for octet in transmute([]byte)value {
        if octet == '\\' {
            slashes += 1
            continue
        }
        copies := 2*slashes+1 if octet == '"' else slashes
        for _ in 0..<copies do strings.write_byte(command, '\\')
        strings.write_byte(command, octet)
        slashes = 0
    }
    for _ in 0..<2*slashes do strings.write_byte(command, '\\')
    strings.write_byte(command, '"')
}

@(private)
build_command :: proc(args: []string) -> (string, bool) {
    command := strings.builder_make(context.temp_allocator)
    for value, index in args {
        if !utf8.valid_string(value) || strings.contains_rune(value, 0) || len(value) > 32760 do return "", false
        if index > 0 do strings.write_byte(&command, ' ')
        append_windows_argument(&command, value)
        if strings.builder_len(command) > 32760 do return "", false
    }
    return strings.to_string(command), true
}

// After this starts Update.exe, the caller exits its own process normally.
launch :: proc(installed: Installation, offer: Offer, restart_arguments: []string) -> string {
    if !validate_installation(installed) do return "Install Conversation with the Windows Setup first."
    destination := destination_path(installed, offer)
    if destination == "" do return "This Windows release cannot update the current installation."
    package_handle, err := open_staged_package(destination, offer, {started=time.tick_now(), timeout=30*time.Second})
    if err != "" do return err
    defer win.CloseHandle(package_handle)
    args := make([dynamic]string, 0, 11+len(restart_arguments), context.temp_allocator)
    append(&args, installed.updater, "apply", "--package", destination, "--waitPid", fmt.tprintf("%d", win.GetCurrentProcessId()),
           "--rootDir", installed.root, "--packageDir", installed.packages)
    if len(restart_arguments) > 0 {
        append(&args, "--")
        append(&args, ..restart_arguments)
    }
    command, valid := build_command(args[:])
    if !valid do return "Could not preserve the Windows startup arguments."
    startup := win.STARTUPINFOW{cb=size_of(win.STARTUPINFOW)}
    process: win.PROCESS_INFORMATION
    if !win.CreateProcessW(win.utf8_to_wstring(installed.updater), win.utf8_to_wstring(command), nil, nil, false,
                           win.CREATE_NO_WINDOW, nil, win.utf8_to_wstring(installed.root), &startup, &process) {
        return "Could not start the Windows update installer."
    }
    win.CloseHandle(process.hThread)
    win.CloseHandle(process.hProcess)
    return ""
}
