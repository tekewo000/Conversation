package gitbackup

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/hash"
import "core:crypto/hkdf"
import "core:crypto/hmac"
import "core:fmt"

DATA_DOMAIN :: "Conversation.data.v1"
DATA_MAGIC :: "CDAT\x01"
IMAGE_MAGIC :: "CIMG\x01"
VAULT_OVERHEAD :: 33
DATA_LIMIT :: 64 * 1024 * 1024
IMAGE_LIMIT :: 25 * 1024 * 1024

bytes :: proc(s: string) -> []byte { return transmute([]byte)s }

vault_fields :: proc(values: ..string) -> []byte {
    size := 0
    for value in values {
        if len(value) > 65536 do return nil
        size += 4 + len(value)
    }
    output := make([]byte, size)
    offset := 0
    for value in values {
        n := u32(len(value))
        output[offset] = byte(n >> 24)
        output[offset + 1] = byte(n >> 16)
        output[offset + 2] = byte(n >> 8)
        output[offset + 3] = byte(n)
        copy(output[offset + 4:], bytes(value))
        offset += 4 + len(value)
    }
    return output
}

derive_key :: proc(root: []byte, person, purpose: string, key: ^[32]byte) -> bool {
    if len(root) != 32 do return false
    info := vault_fields(person, purpose)
    if info == nil do return false
    defer delete(info)
    hkdf.extract_and_expand(.SHA256, bytes(DATA_DOMAIN), root, info, key[:])
    return true
}

// CDAT v1 used by Android both in person storage and Git backups.
data_seal :: proc(root: []byte, person, purpose, path: string, plain: []byte) -> ([]byte, bool) {
    if len(plain) > DATA_LIMIT do return nil, false
    key: [32]byte
    if !derive_key(root, person, purpose, &key) do return nil, false
    defer crypto.zero_explicit(&key, size_of(key))
    aad := vault_fields(DATA_DOMAIN, person, purpose, path)
    if aad == nil do return nil, false
    defer delete(aad)
    encoded := make([]byte, VAULT_OVERHEAD + len(plain))
    copy(encoded, bytes(DATA_MAGIC))
    nonce := encoded[5:17]
    crypto.rand_bytes(nonce)
    finish := len(encoded) - 16
    aead.seal(.AES_GCM_256, encoded[17:finish], encoded[finish:], key[:], nonce, aad, plain)
    return encoded, true
}

data_open :: proc(root: []byte, person, purpose, path: string, encoded: []byte) -> ([]byte, bool) {
    if !valid_envelope(encoded, DATA_MAGIC, DATA_LIMIT) do return nil, false
    key: [32]byte
    if !derive_key(root, person, purpose, &key) do return nil, false
    defer crypto.zero_explicit(&key, size_of(key))
    aad := vault_fields(DATA_DOMAIN, person, purpose, path)
    if aad == nil do return nil, false
    defer delete(aad)
    return open_envelope(key[:], aad, encoded)
}

image_open :: proc(root: []byte, person, name: string, encoded: []byte) -> ([]byte, bool) {
    if len(root) != 32 || !valid_envelope(encoded, IMAGE_MAGIC, IMAGE_LIMIT) || len(encoded) == VAULT_OVERHEAD do return nil, false
    aad := fmt.aprintf("Conversation.image.v1\n%s\n%s", person, name)
    defer delete(aad)
    return open_envelope(root, bytes(aad), encoded)
}

valid_envelope :: proc(encoded: []byte, magic: string, limit: int) -> bool {
    return len(encoded) >= VAULT_OVERHEAD && len(encoded) <= limit + VAULT_OVERHEAD && string(encoded[:5]) == magic
}

open_envelope :: proc(key, aad, encoded: []byte) -> ([]byte, bool) {
    finish := len(encoded) - 16
    plain := make([]byte, finish - 17)
    if !aead.open(.AES_GCM_256, plain, key, encoded[5:17], aad, encoded[17:finish], encoded[finish:]) {
        delete(plain)
        return nil, false
    }
    return plain, true
}

object_id :: proc(root: []byte, person, logical_path, digest: string) -> string {
    key, tag: [32]byte
    assert(derive_key(root, person, "backup-path", &key))
    defer crypto.zero_explicit(&key, size_of(key))
    field := vault_fields(fmt.aprintf("%s\n%s", logical_path, digest))
    hmac.sum(.SHA256, tag[:], field, key[:])
    return hex_lower(tag[:])
}

sha256 :: proc(data: []byte) -> string {
    digest: [32]byte
    hash.hash_bytes_to_buffer(.SHA256, data, digest[:])
    return hex_lower(digest[:])
}

hex_lower :: proc(data: []byte) -> string {
    alphabet := "0123456789abcdef"
    out := make([]byte, len(data) * 2)
    for value, i in data {
        out[i * 2] = alphabet[value >> 4]
        out[i * 2 + 1] = alphabet[value & 15]
    }
    return string(out)
}
