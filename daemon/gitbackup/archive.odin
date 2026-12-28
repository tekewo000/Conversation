#+feature dynamic-literals
package gitbackup

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

ARCHIVE_FORMAT :: "conversation-person-git-v1"
FORMAT_FILE :: "{\"format\":\"conversation-encrypted-v1\"}\n"
MANIFEST_LIMIT :: 1024 * 1024
BATCH_LIMIT :: 42 * 1024 * 1024

Batch :: struct {
    from, through: i64,
    has_more: bool,
    journal: []byte,
    ends: [dynamic]int,
    manifest: json.Object,
    files: map[string][]byte,
}

build_batch :: proc(directory, person: string, repository_id: i64, key, source, icon: []byte,
                    display, delta: string, expected_cursor: i64) -> (Batch, bool) {
    object: json.Object
    if len(delta) > 40 * 1024 * 1024 || json.unmarshal_string(delta, &object, .JSON) != nil do return {}, false
    version, _ := integer_value(object, "format")
    from, from_ok := integer_value(object, "from_cursor")
    through, through_ok := integer_value(object, "through_cursor")
    records, records_ok := object["records"].(json.Array)
    more, more_ok := object["has_more"].(json.Boolean)
    info, info_ok := object["person"].(json.Object)
    if version != 1 || !from_ok || !through_ok || !records_ok || !info_ok || !more_ok ||
       from < 0 || from != expected_cursor || through < from || through - from != i64(len(records)) ||
       len(records) > 256 || (more && len(records) == 0) || string_value(info, "id") != person {
        return {}, false
    }

    person_name := string_value(info, "name")
    profile, profile_ok := info["profile"].(json.String)
    source_hash := sha256(source)
    if len(person_name) == 0 || len(person_name) > 256 || !profile_ok || len(profile) > 128 * 1024 ||
       len(source) > 2 * 1024 * 1024 || string_value(info, "source_sha256") != source_hash {
        return {}, false
    }

    batch := Batch{from = from, through = from, has_more = more, files = make(map[string][]byte)}
    persona := json.Object{"format" = json.Integer(1), "id" = json.String(person), "name" = json.String(person_name),
                           "profile" = profile, "source_sha256" = json.String(source_hash)}
    if display != "" {
        persona["display_name"] = json.String(display)
        batch.files["display-name.json"] = canonical_line(json.Object{"format" = json.Integer(1), "name" = json.String(display)})
    }
    if len(icon) > 0 {
        persona["image_encryption"] = json.String("conversation-images-v1")
        persona["icon_sha256"] = json.String(sha256(icon))
        batch.files["icon.png.enc"] = icon
    }
    batch.files["person.md"] = source
    settings := canonical_line(persona)
    batch.files["persona.json"] = settings
    persona_hash := sha256(settings)

    limit := BATCH_LIMIT - len(source) - len(settings) - len(icon) - 4096
    journal := strings.builder_make()
    known_attachments := make(map[string]bool)
    attachment_bytes := 0
    for record_value, index in records {
        record, valid := record_value.(json.Object)
        cursor, cursor_ok := integer_value(record, "cursor")
        events, events_ok := record["events"].(json.Array)
        if !valid || !cursor_ok || !events_ok || len(events) == 0 || cursor != from + i64(index) + 1 do return {}, false
        line := canonical_line(record)
        names := make(map[string]bool)
        collect_references(record, &names)
        additions := make(map[string][]byte)
        next_size := attachment_bytes + strings.builder_len(journal) + len(line)
        for name in names {
            if known_attachments[name] do continue
            path, content, ok := read_attachment(directory, person, key, name)
            if !ok do return {}, false
            additions[path] = content
            next_size += len(content)
            if next_size > limit do break
        }
        if next_size > limit {
            if batch.through == from do return {}, false
            batch.has_more = true
            break
        }
        for path, content in additions {
            batch.files[path] = content
            attachment_bytes += len(content)
        }
        for name in names do known_attachments[name] = true
        strings.write_bytes(&journal, line)
        append(&batch.ends, strings.builder_len(journal))
        batch.through = cursor
    }
    batch.journal = bytes(strings.to_string(journal))
    segment := ""
    if batch.through > from {
        segment = fmt.aprintf("events/%08d/%020d-%020d.jsonl", from / 10000, from + 1, batch.through)
        batch.files[segment] = batch.journal
    }
    event_hash := sha256(batch.journal)
    batch_hash := sha256(bytes(fmt.aprintf("%s\n%d\n%d\n%d\n%s\n%s\n%s", person, repository_id, from, batch.through, source_hash, persona_hash, event_hash)))
    batch.manifest = marker(person, repository_id)
    batch.manifest["complete"] = json.Boolean(true)
    batch.manifest["cursor"] = json.Integer(batch.through)
    batch.manifest["source_sha256"] = json.String(source_hash)
    batch.manifest["persona_sha256"] = json.String(persona_hash)
    batch.manifest["events"] = json.Object{"namespace" = json.String("events/"), "encoding" = json.String("utf8-jsonl"),
                                           "record" = json.String("one-transaction"), "cursor_key" = json.String("cursor")}
    batch.manifest["latest_batch"] = json.Object{"from_cursor" = json.Integer(from), "through_cursor" = json.Integer(batch.through),
        "path" = json.String(segment), "records_sha256" = json.String(event_hash), "sha256" = json.String(batch_hash)}
    return batch, true
}

marker :: proc(person: string, repository_id: i64) -> json.Object {
    return {"format" = json.String(ARCHIVE_FORMAT), "person_id" = json.String(person),
            "repository_id" = json.Integer(repository_id), "complete" = json.Boolean(false), "cursor" = json.Integer(0)}
}

encode_archive :: proc(key: []byte, person: string, batch: ^Batch, previous: json.Object) -> (json.Array, bool) {
    entries := make(json.Object, len(previous) + len(batch.files))
    for name, entry in previous do entries[name] = entry
    if "icon.png.enc" not_in batch.files do delete_key(&entries, "icon.png.enc")
    if "display-name.json" not_in batch.files do delete_key(&entries, "display-name.json")
    additions: json.Array
    for path, plain in batch.files {
        digest := sha256(plain)
        existing, present := entries[path].(json.Object)
        if present && string_value(existing, "sha256") == digest do continue
        target := fmt.aprintf("objects/%s.enc", object_id(key, person, path, digest))
        sealed, ok := data_seal(key, person, "backup", path, plain)
        if !ok do return nil, false
        entries[path] = json.Object{"file" = json.String(target), "size" = json.Integer(len(plain)), "sha256" = json.String(digest),
                                   "encrypted_sha256" = json.String(sha256(sealed))}
        append(&additions, addition(target, sealed))
    }
    batch.manifest["files"] = entries
    manifest, err := json.marshal(batch.manifest)
    if err != nil || len(manifest) > MANIFEST_LIMIT do return nil, false
    sealed, ok := data_seal(key, person, "backup", "archive.json", manifest)
    if !ok do return nil, false
    append(&additions, addition("archive.enc", sealed), addition("format.json", bytes(FORMAT_FILE)))
    return additions, true
}

addition :: proc(path: string, encoded: []byte) -> json.Object {
    return {"path" = json.String(path), "contents" = json.String(base64.encode(encoded))}
}

collect_references :: proc(value: json.Value, names: ^map[string]bool) {
    #partial switch item in value {
    case json.String:
        text := string(item)
        start := 0
        prefix :: "](attachment:"
        for start < len(text) {
            found := strings.index(text[start:], prefix)
            if found < 0 do break
            bracket := start + found
            start = bracket + len(prefix)
            end := strings.index_byte(text[start:min(start + 71, len(text))], ')')
            if end < 0 do continue
            name := text[start:start + end]
            if !valid_attachment(name) do continue
            for i := bracket - 1; i >= 0 && bracket - i <= 641; i -= 1 {
                if text[i] == '\n' || text[i] == '\r' || text[i] == ']' do break
                if text[i] == '[' {
                    if strings.rune_count(text[i + 1:bracket]) <= 160 do names^[name] = true
                    break
                }
            }
        }
    case json.Object:
        for _, entry in item do collect_references(entry, names)
    case json.Array:
        for entry in item do collect_references(entry, names)
    }
}

valid_attachment :: proc(name: string) -> bool {
    if len(name) < 68 || len(name) > 69 || name[64] != '.' do return false
    for i in 0..<64 { if !ascii_hex(name[i]) do return false }
    switch name[65:] {
    case "jpg", "png", "webp", "gif", "mp4", "webm", "mov", "pdf", "txt": return true
    }
    return false
}

read_attachment :: proc(directory, person: string, key: []byte, name: string) -> (string, []byte, bool) {
    path := fmt.aprintf("media/%s", name)
    encoded, ok := read_bounded(fmt.aprintf("%s/%s", directory, path), IMAGE_LIMIT + VAULT_OVERHEAD)
    if !ok do return "", nil, false
    image := name[65:] == "jpg" || name[65:] == "png" || name[65:] == "webp" || name[65:] == "gif"
    plain: []byte
    authenticated: bool
    if image {
        plain, authenticated = image_open(key, person, name, encoded)
    } else {
        plain, authenticated = data_open(key, person, "file", path, encoded)
    }
    if !authenticated || len(plain) == 0 || sha256(plain) != name[:64] {
        wipe(plain)
        return "", nil, false
    }
    if image {
        wipe(plain)
        return fmt.aprintf("%s.enc", path), encoded, true
    }
    return path, plain, true
}

string_value :: proc(obj: json.Object, key: string) -> string {
    value, _ := obj[key].(json.String)
    return string(value)
}

integer_value :: proc(obj: json.Object, key: string) -> (i64, bool) {
    return obj[key].(json.Integer)
}

canonical_line :: proc(value: json.Value) -> []byte {
    out := strings.builder_make()
    write_canonical(&out, value)
    strings.write_byte(&out, '\n')
    return bytes(strings.to_string(out))
}

write_canonical :: proc(out: ^strings.Builder, value: json.Value) {
    switch item in value {
    case json.Object:
        keys := make([dynamic]string, 0, len(item))
        defer delete(keys)
        for name in item do append(&keys, name)
        slice.sort(keys[:])
        strings.write_byte(out, '{')
        for name, i in keys {
            if i > 0 do strings.write_byte(out, ',')
            write_quoted(out, name)
            strings.write_byte(out, ':')
            write_canonical(out, item[name])
        }
        strings.write_byte(out, '}')
    case json.Array:
        strings.write_byte(out, '[')
        for entry, i in item {
            if i > 0 do strings.write_byte(out, ',')
            write_canonical(out, entry)
        }
        strings.write_byte(out, ']')
    case json.String:
        write_quoted(out, string(item))
    case json.Integer:
        buffer: [32]byte
        strings.write_string(out, strconv.write_int(buffer[:], item, 10))
    case json.Float:
        raw, err := json.marshal(item)
        assert(err == nil)
        defer delete(raw)
        strings.write_bytes(out, raw)
    case json.Boolean:
        strings.write_string(out, "true" if item else "false")
    case json.Null:
        strings.write_string(out, "null")
    }
}

// Android's JSONStringer escapes the solidus as well as quotes and controls.
write_quoted :: proc(out: ^strings.Builder, value: string) {
    strings.write_byte(out, '"')
    for i in 0..<len(value) {
        c := value[i]
        switch c {
        case '"', '\\', '/':
            strings.write_byte(out, '\\')
            strings.write_byte(out, c)
        case '\b': strings.write_string(out, "\\b")
        case '\f': strings.write_string(out, "\\f")
        case '\n': strings.write_string(out, "\\n")
        case '\r': strings.write_string(out, "\\r")
        case '\t': strings.write_string(out, "\\t")
        case:
            if c < 32 {
                alphabet := "0123456789abcdef"
                strings.write_string(out, "\\u00")
                strings.write_byte(out, alphabet[c >> 4])
                strings.write_byte(out, alphabet[c & 15])
            } else {
                strings.write_byte(out, c)
            }
        }
    }
    strings.write_byte(out, '"')
}
