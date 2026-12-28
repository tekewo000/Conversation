package main

import "gitbackup"
import "core:crypto"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

ATTACHMENT_MAX :: 25*1024*1024
ATTACHMENT_OVERHEAD :: 33
ATTACHMENT_BUDGET :: 12*1024*1024

Attachment_Ref :: struct {
    name, file: string,
    first, end: int,
}

next_attachment :: proc(text: string, after: int) -> (ref: Attachment_Ref, ok: bool) {
    marker :: "](attachment:"
    scan := after
    for scan < len(text) {
        middle := strings.index(text[scan:], marker)
        if middle < 0 do return
        middle += scan
        scan = middle+len(marker)
        length := strings.index_byte(text[scan:min(len(text), scan+73)], ')')
        if length < 0 do continue
        file := text[scan:scan+length]
        if _, _, valid := media_name(fmt.tprintf("media/%s", file)); !valid do continue
        first := middle-1
        for first >= after && middle-first <= 641 {
            if text[first] == '[' || text[first] == ']' || text[first] == '\r' || text[first] == '\n' do break
            first -= 1
        }
        if first < after || text[first] != '[' do continue
        name := text[first+1:middle]
        if utf8.rune_count_in_string(name) > 160 do continue
        if first > after && text[first-1] == '!' do first -= 1
        return Attachment_Ref{name, file, first, scan+length+1}, true
    }
    return
}

attachment_bytes :: proc(directory, id, name: string, key: []byte, max_bytes: int) -> ([]byte, bool) {
    relative := fmt.tprintf("media/%s", name)
    file_path := fmt.tprintf("%s/%s", directory, relative)
    _, image, valid := media_name(relative)
    if !valid || !safe_file(file_path) do return nil, false
    file, err := os.open(file_path)
    if err != nil do return nil, false
    defer os.close(file)
    size, stat_err := os.file_size(file)
    if stat_err != nil || size <= ATTACHMENT_OVERHEAD || size > i64(max_bytes+ATTACHMENT_OVERHEAD) do return nil, false
    encoded, read_err := os.read_entire_file(file, context.allocator)
    defer delete(encoded)
    if read_err != nil do return nil, false
    bytes: []byte
    authentic: bool
    if image {
        bytes, authentic = gitbackup.image_open(key, id, name, encoded)
    } else {
        bytes, authentic = gitbackup.data_open(key, id, "file", relative, encoded)
    }
    if !authentic || len(bytes) == 0 || len(bytes) > max_bytes || sha256_hex(bytes) != name[:64] {
        if len(bytes) > 0 do crypto.zero_explicit(raw_data(bytes), len(bytes))
        delete(bytes)
        return nil, false
    }
    return bytes, true
}

attachment_object :: proc(typ, key, value: string) -> json.Object {
    object := make(json.Object, 3, context.temp_allocator)
    object["type"] = json.String(typ)
    object[key] = json.String(value)
    return object
}

attachment_content :: proc(reference: Attachment_Ref, data: []byte) -> json.Object {
    extension := reference.file[65:]
    binary := string(data)
    mime: string
    switch extension {
    case "txt":
        if !utf8.valid_string(binary) do return nil
        return attachment_object("input_text", "text", strings.clone(binary, context.temp_allocator))
    case "pdf":
        if !strings.has_prefix(binary, "%PDF-") do return nil
        content := fmt.tprintf("data:application/pdf;base64,%s", base64.encode(data, allocator=context.temp_allocator))
        filename := reference.name
        if !strings.has_suffix(filename, ".pdf") do filename = fmt.tprintf("%s.pdf", filename)
        result := attachment_object("input_file", "file_data", content)
        result["filename"] = json.String(filename)
        return result
    case "jpg":
        if !strings.has_prefix(binary, "\xff\xd8\xff") do return nil
        mime = "jpeg"
    case "png":
        if !strings.has_prefix(binary, "\x89PNG\r\n\x1a\n") do return nil
        mime = "png"
    case "webp":
        if len(binary) < 12 || !strings.has_prefix(binary, "RIFF") || binary[8:12] != "WEBP" do return nil
        mime = "webp"
    case "gif":
        if !strings.has_prefix(binary, "GIF87a") && !strings.has_prefix(binary, "GIF89a") do return nil
        mime = "gif"
    case:
        return nil
    }
    uri := fmt.tprintf("data:image/%s;base64,%s", mime, base64.encode(data, allocator=context.temp_allocator))
    return attachment_object("input_image", "image_url", uri)
}

attachment_parts :: proc(directory, id, text: string) -> (json.Array, string) {
    refs: [4]Attachment_Ref
    count, cursor := 0, 0
    for {
        next, found := next_attachment(text, cursor)
        if !found do break
        if count == len(refs) do return nil, "A message can contain at most four attachments."
        refs[count] = next
        count += 1
        cursor = next.end
    }
    if count == 0 do return nil, ""

    key := load_secret(fmt.tprintf("%s/recovery.dpapi", directory))
    defer delete(key)
    defer if len(key) > 0 do crypto.zero_explicit(raw_data(key), len(key))
    if len(key) != 32 do return nil, "Cannot read the person's attachment key."
    message := strings.builder_make(context.temp_allocator)
    parts := make(json.Array, 1, 1+2*count, context.temp_allocator)
    cursor = 0
    budget := ATTACHMENT_BUDGET
    for reference in refs[:count] {
        strings.write_string(&message, text[cursor:reference.first])
        cursor = reference.end
        extension := reference.file[65:]
        if extension == "mp4" || extension == "webm" || extension == "mov" {
            return nil, "This PC can send image, PDF and text attachments to the conversation model."
        }
        limit := ATTACHMENT_MAX
        if extension == "pdf" do limit = 4*1024*1024
        if extension == "txt" do limit = 256*1024
        data, verified := attachment_bytes(directory, id, reference.file, key, limit)
        defer delete(data)
        defer if len(data) > 0 do crypto.zero_explicit(raw_data(data), len(data))
        if !verified do return nil, "An attachment is missing, invalid or too large."
        // Reserve encoded length and label overhead before making an extra
        // copy of the content. Text escapes may expand to six bytes per byte.
        cost := 4*((len(data)+2)/3) if extension != "txt" else 6*len(data)
        budget -= cost+2*512+3*len(reference.name)
        if budget < 0 do return nil, "The attachments exceed the 12 MiB request limit."
        part := attachment_content(reference, data)
        if part == nil do return nil, "An attachment does not match its file type."
        append(&parts, attachment_object("input_text", "text", fmt.tprintf("添付: %s", reference.name)), part)
    }
    strings.write_string(&message, text[cursor:])
    body := strings.trim_space(strings.to_string(message))
    if body == "" do body = "添付ファイルを送ります。"
    parts[0] = attachment_object("input_text", "text", body)
    return parts, ""
}
