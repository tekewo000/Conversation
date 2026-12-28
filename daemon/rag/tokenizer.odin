package rag

import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

TOKEN_LIMIT :: 256
TEXT_BYTE_LIMIT :: 262144

// The pinned Ruri model uses SentencePiece Unigram with an identity
// normalizer, escaped ASCII spaces, no dummy prefix, and byte fallback.
Tokenizer :: struct {
    first: [256]i32,
    nodes: [dynamic]Trie_Node,
    unknown_score: f32,
    byte_ids: [256]i32,
}

Trie_Node :: struct {
    child, sibling: i32,
    key: byte,
    id: i32,
    score: f32,
}

Proto_Field :: struct {
    number, wire: u64,
    value: u64,
    data: []byte,
}

take_varint :: proc(data: ^[]byte) -> (value: u64, ok: bool) {
    for shift in 0..<10 {
        if len(data^) == 0 do return 0, false
        digit := data^[0]
        data^ = data^[1:]
        if shift == 9 && digit > 1 do return 0, false
        value |= u64(digit & 0x7f) << uint(7*shift)
        if digit < 0x80 do return value, true
    }
    return 0, false
}

take_field :: proc(data: ^[]byte) -> (field: Proto_Field, ok: bool) {
    key, key_ok := take_varint(data)
    if !key_ok || key < 8 do return {}, false
    field.number, field.wire = key >> 3, key & 7
    width: int
    switch field.wire {
    case 0:
        field.value, ok = take_varint(data)
        return
    case 1:
        width = 8
    case 2:
        size, size_ok := take_varint(data)
        if !size_ok || size > u64(len(data^)) do return {}, false
        width = int(size)
    case 5:
        width = 4
    case:
        return {}, false
    }
    if width > len(data^) do return {}, false
    field.data, data^ = data^[:width], data^[width:]
    return field, true
}

trainer_matches :: proc(payload: []byte) -> bool {
    body := payload
    byte_fallback := false
    for len(body) > 0 {
        field, ok := take_field(&body)
        if !ok do return false
        switch field.number {
        case 3, 24, 35, 40, 41, 42:
            if field.wire != 0 do return false
            switch field.number {
            case 3, 41:
                if field.value != 1 do return false
            case 24, 40:
                if field.value != 0 do return false
            case 35:
                byte_fallback = field.value == 1
            case 42:
                if field.value != 2 do return false
            }
        }
    }
    return byte_fallback
}

normalizer_matches :: proc(payload: []byte) -> bool {
    body := payload
    identity, remove_spaces := false, true
    for len(body) > 0 {
        field, ok := take_field(&body)
        if !ok do return false
        switch field.number {
        case 1:
            identity = field.wire == 2 && string(field.data) == "identity"
        case 2, 6:
            if field.wire != 2 || len(field.data) != 0 do return false
        case 4:
            remove_spaces = field.wire != 0 || field.value != 0
        case 5:
            if field.wire != 0 || field.value != 1 do return false
        }
    }
    return identity && !remove_spaces
}

trie_child :: #force_inline proc(nodes: []Trie_Node, child: i32, key: byte) -> i32 {
    child := child
    for child != 0 {
        if nodes[child].key == key do return child
        child = nodes[child].sibling
    }
    return 0
}

trie_insert :: proc(t: ^Tokenizer, piece: []byte, id: i32, score: f32) -> bool {
    cursor := t.first[piece[0]]
    if cursor == 0 {
        cursor = i32(len(t.nodes))
        append(&t.nodes, Trie_Node{id = -1, key = piece[0]})
        t.first[piece[0]] = cursor
    }
    for key in piece[1:] {
        child := trie_child(t.nodes[:], t.nodes[cursor].child, key)
        if child == 0 {
            child = i32(len(t.nodes))
            append(&t.nodes, Trie_Node{id = -1, key = key, sibling = t.nodes[cursor].child})
            t.nodes[cursor].child = child
        }
        cursor = child
    }
    if t.nodes[cursor].id != -1 do return false
    t.nodes[cursor].id = id
    t.nodes[cursor].score = score
    return true
}

add_piece :: proc(t: ^Tokenizer, payload: []byte, id: i32) -> bool {
    data := payload
    piece: []byte
    score: f32
    kind: u64 = 1
    for len(data) > 0 {
        field, ok := take_field(&data)
        if !ok do return false
        switch field.number {
        case 1:
            if field.wire != 2 do return false
            piece = field.data
        case 2:
            if field.wire != 5 do return false
            bits := u32(field.data[0]) | (u32(field.data[1]) << 8) |
                    (u32(field.data[2]) << 16) | (u32(field.data[3]) << 24)
            score = transmute(f32)bits
        case 3:
            if field.wire != 0 do return false
            kind = field.value
        }
    }
    if len(piece) == 0 || len(piece) > 128 || !utf8.valid_string(string(piece)) ||
       math.is_nan(score) || math.is_inf(score, 0) {
        return false
    }
    switch kind {
    case 1: // Normal vocabulary.
        t.unknown_score = min(t.unknown_score, score)
        return trie_insert(t, piece, id, score)
    case 2:
        return id == 0 && string(piece) == "<unk>"
    case 3: // Control vocabulary is never selected by the lattice.
        return (id != 1 || string(piece) == "<s>") && (id != 2 || string(piece) == "</s>")
    case 6:
        if len(piece) != 6 || string(piece[:3]) != "<0x" || piece[5] != '>' do return false
        value, ok := strconv.parse_uint(string(piece[3:5]), 16)
        if !ok || value > 255 || t.byte_ids[value] != 0 do return false
        t.byte_ids[value] = id
        return true
    }
    return false
}

load_tokenizer :: proc(t: ^Tokenizer, model: []byte) -> (ok: bool) {
    if len(model) > 4*1024*1024 do return false
    t.nodes = make([dynamic]Trie_Node, 1, 164000)
    defer if !ok do delete(t.nodes)
    data := model
    id: i32
    trainer_ok, normalizer_ok: bool
    for len(data) > 0 {
        field, valid := take_field(&data)
        if !valid do return false
        switch field.number {
        case 1:
            if field.wire != 2 || id >= 102400 || !add_piece(t, field.data, id) do return false
            id += 1
        case 2:
            trainer_ok = field.wire == 2 && trainer_matches(field.data)
        case 3:
            normalizer_ok = field.wire == 2 && normalizer_matches(field.data)
        }
    }
    if id != 102400 || !trainer_ok || !normalizer_ok do return false
    for byte_id in t.byte_ids {
        if byte_id == 0 do return false
    }
    t.unknown_score -= 10
    return true
}

Path_Node :: struct {
    from: i32, // One plus the byte offset, so zero marks an unreachable end.
    id: i32,
    score: f32,
}

update_path :: #force_inline proc(end: ^Path_Node, start: int, id: i32, score: f32) {
    if end.from == 0 || score > end.score {
        end^ = {i32(start+1), id, score}
    }
}

tokenize :: proc(t: ^Tokenizer, text: string, tokens: ^[TOKEN_LIMIT]i64) -> (count: int, ok: bool) {
    if len(text) > TEXT_BYTE_LIMIT do return 0, false
    // UTF-8 is already validated at the core boundary for documents and at
    // the WebSocket boundary for queries. Reject invalid caller input here too.
    if !utf8.valid_string(text) do return 0, false
    normalized, allocated := strings.replace_all(text, " ", "▁", context.allocator)
    defer if allocated do delete(normalized)
    path := make([]Path_Node, len(normalized)+1)
    defer delete(path)
    for start := 0; start < len(normalized); {
        _, width := utf8.decode_rune(normalized[start:])
        score := path[start].score
        single := false
        child := t.first[normalized[start]]
        for right := start+1; child != 0; right += 1 {
            node := &t.nodes[child]
            if node.id != -1 {
                update_path(&path[right], start, node.id, score+node.score)
                single = single || right == start+width
            }
            if right == len(normalized) do break
            child = trie_child(t.nodes[:], node.child, normalized[right])
        }
        if !single do update_path(&path[start+width], start, 0, score+t.unknown_score)
        start += width
    }
    // Backtrack into a circular buffer that retains the first 254 tokens.
    // The complete lattice can affect the segmentation near the cutoff.
    reverse: [TOKEN_LIMIT-2]i64
    size := 0
    for tail := len(normalized); tail > 0; {
        node := path[tail]
        head := int(node.from)-1
        if node.id == 0 {
            for i := tail-1; i >= head; i -= 1 {
                reverse[size % len(reverse)] = i64(t.byte_ids[normalized[i]])
                size += 1
            }
        } else {
            reverse[size % len(reverse)] = i64(node.id)
            size += 1
        }
        tail = head
    }
    count = min(size, len(reverse))
    tokens[0] = 1
    for i in 0..<count {
        tokens[i+1] = reverse[(size-1-i) % len(reverse)]
    }
    tokens[count+1] = 2
    return count+2, true
}
