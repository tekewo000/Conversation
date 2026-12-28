package rag

import db "../../core"
import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:simd"
import "core:strings"
import threading "core:sync"

// One Index per open profile. Its owner joins in-flight lookups and the
// indexing worker before closing or switching the database.
Index :: struct {
    model: Model,
    tokenizer: Tokenizer,
    cursor: i64,
    gate: threading.Mutex,
    records: [dynamic]Vector_Record,
    slots: map[i64]int,
}

Vector_Record :: struct {
    vector: Vector,
    id: i64,
}

BATCH_LIMIT :: 16
Batch :: struct {
    from, through: i64,
    count: int,
    items: [BATCH_LIMIT]Batch_Item,
}

Batch_Item :: struct {
    id, supersedes: i64,
    document: string,
}

open :: proc(index: ^Index, assets: string) -> (ok: bool) {
    if index.model.session != nil do return false
    if assets == "" do return false
    tokenizer_path, join_error := filepath.join({assets, "tokenizer.model"})
    if join_error != nil do return false
    defer delete(tokenizer_path)
    file, open_error := os.open(tokenizer_path)
    if open_error != nil do return false
    defer os.close(file)
    size, size_error := os.file_size(file)
    if size_error != nil || size <= 0 || size > 4*1024*1024 do return false
    encoded, read_error := os.read_entire_file(file, context.allocator)
    if read_error != nil do return false
    defer delete(encoded)
    if !load_tokenizer(&index.tokenizer, encoded) {
        index.tokenizer = {}
        return false
    }
    defer if !ok do close(index)
    if !open_model(&index.model, assets) do return false
    index.records = make([dynamic]Vector_Record, 0, 128)
    index.slots = make(map[i64]int, 128)
    return true
}

close :: proc(index: ^Index) {
    close_model(&index.model)
    delete(index.tokenizer.nodes)
    delete(index.records)
    delete(index.slots)
    index^ = {}
}

// The host has already excluded active queries and index batches.
reset :: proc(index: ^Index) {
    index.cursor = 0
    clear(&index.records)
    clear(&index.slots)
}

// Read and own the next batch while the caller holds the core's lock.
// There is one writer. Apply or discard a batch before reading another.
read_batch :: proc(index: ^Index, batch: ^Batch) -> (ok: bool) {
    if index.model.session == nil || batch.count != 0 do return false
    raw := db.conversation_embedding_batch(index.cursor)
    if raw == nil do return false
    Item :: struct {
        id, supersedes_id: i64,
        actor, subject, scope, text: string,
        current: bool,
    }
    response: struct {
        through_id: i64,
        items: []Item,
    }
    scratch: mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch)
    defer mem.dynamic_arena_destroy(&scratch)
    err := json.unmarshal_string(string(raw), &response, .JSON, mem.dynamic_arena_allocator(&scratch))
    if err != nil || len(response.items) == 0 || len(response.items) > BATCH_LIMIT do return false
    defer if !ok do discard_batch(batch)
    batch.from = index.cursor
    previous := batch.from
    for item in response.items {
        if item.id <= previous || item.id > response.through_id ||
           item.supersedes_id < 0 || item.supersedes_id >= item.id {
            return false
        }
        if item.current {
            document, err := strings.concatenate({"検索文書: ", item.actor, " / ", item.subject, " / ", item.scope, " / ", item.text})
            if err != nil do return false
            batch.items[batch.count].document = document
        }
        batch.items[batch.count].id = item.id
        batch.items[batch.count].supersedes = item.supersedes_id
        batch.count += 1
        previous = item.id
    }
    batch.through = previous
    return batch.through == response.through_id
}

discard_batch :: proc(batch: ^Batch) {
    for item in batch.items[:batch.count] do delete(item.document)
    batch^ = {}
}

// Inference does not use the database or hold the vector lock. The cursor
// advances alongside the vector mutations, so a failed batch can be retried.
apply_batch :: proc(index: ^Index, batch: ^Batch) -> bool {
    defer discard_batch(batch)
    if batch.count == 0 || batch.from != index.cursor do return false
    vectors: [BATCH_LIMIT]Vector
    for item, i in batch.items[:batch.count] {
        if item.document == "" do continue
        vector, ok := embed(&index.model, &index.tokenizer, item.document)
        if !ok do return false
        vectors[i] = vector
    }
    threading.mutex_lock(&index.gate)
    defer threading.mutex_unlock(&index.gate)
    for item, i in batch.items[:batch.count] {
        if item.supersedes > 0 do remove(index, item.supersedes)
        if item.document != "" {
            index.slots[item.id] = len(index.records)
            append(&index.records, Vector_Record{vectors[i], item.id})
        }
    }
    index.cursor = batch.through
    return true
}

// Convenience for a single-threaded caller with exclusive access to the core.
sync :: proc(index: ^Index) -> bool {
    batch: Batch
    return read_batch(index, &batch) && apply_batch(index, &batch)
}

remove :: proc(index: ^Index, id: i64) {
    slot, found := index.slots[id]
    if !found do return
    last := len(index.records)-1
    if slot != last {
        moved := index.records[last]
        index.records[slot] = moved
        index.slots[moved.id] = slot
    }
    pop(&index.records)
    delete_key(&index.slots, id)
}

// Match Android's top 24 and cosine similarity cutoff.
LIMIT :: 24
MIN_SIMILARITY :: f32(0.65)

Match :: struct {
    id: i64,
    score: f32,
}

dot :: #force_inline proc(a, b: ^Vector) -> f32 {
    sum, sum1, sum2, sum3: Vector_Lane
    for i := 0; i < len(a^); i += 4 {
        sum += a[i]*b[i]
        sum1 += a[i+1]*b[i+1]
        sum2 += a[i+2]*b[i+2]
        sum3 += a[i+3]*b[i+3]
    }
    return simd.reduce_add_bisect((sum+sum1)+(sum2+sum3))
}

better :: #force_inline proc(a, b: Match) -> bool {
    return a.score > b.score || (a.score == b.score && a.id < b.id)
}

rank :: proc(records: []Vector_Record, query: ^Vector, matches: ^[LIMIT]Match) -> int {
    count := 0
    for &record in records {
        score := dot(query, &record.vector)
        if score < MIN_SIMILARITY do continue
        entry := Match{record.id, score}
        if count == LIMIT && !better(entry, matches[LIMIT-1]) do continue
        at, right := 0, min(count, LIMIT-1)
        for at < right {
            mid := at+(right-at)/2
            if better(entry, matches[mid]) {
                right = mid
            } else {
                at = mid+1
            }
        }
        end := min(count+1, LIMIT)
        copy(matches[at+1:end], matches[at:end-1])
        matches[at] = entry
        count = end
    }
    return count
}

// Own the returned JSON with the caller allocator. An empty string signals
// that the caller can use the core's lexical path without candidate IDs.
candidates :: proc(index: ^Index, text: string) -> string {
    if index.model.session == nil || text == "" || len(text) > TEXT_BYTE_LIMIT-len("検索クエリ: ") do return ""
    threading.mutex_lock(&index.gate)
    empty := len(index.records) == 0
    threading.mutex_unlock(&index.gate)
    if empty do return ""
    input, allocation_error := strings.concatenate({"検索クエリ: ", text})
    if allocation_error != nil do return ""
    defer delete(input)
    query, ok := embed(&index.model, &index.tokenizer, input)
    if !ok do return ""
    matches: [LIMIT]Match
    threading.mutex_lock(&index.gate)
    count := rank(index.records[:], &query, &matches)
    threading.mutex_unlock(&index.gate)
    ids: [LIMIT]i64
    for i in 0..<count do ids[i] = matches[i].id
    encoded, error := json.marshal(ids[:count])
    return string(encoded) if error == nil else ""
}
