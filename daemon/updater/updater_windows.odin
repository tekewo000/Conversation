#+build windows
package updater

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import win "core:sys/windows"
import "core:time"
import "core:unicode/utf8"

PACKAGE_ID :: "ConversationDesktop"
CHANNEL :: "win"
MANIFEST_NAME :: "conversation-pc-update.json"
SIGNATURE_NAME :: "conversation-pc-update.sig"
API_PATH :: "/repos/tekewo000/Conversation/releases"
DOWNLOAD_PATH :: "/tekewo000/Conversation/releases/download/pc-v"
RELEASE_URL :: "https://github.com/tekewo000/Conversation/releases/tag/pc-v"
METADATA_LIMIT :: 8*1024*1024
MANIFEST_LIMIT :: 4096
PACKAGE_LIMIT :: 512*1024*1024

VERSION :: #load("../VERSION", string)
@(private)
OFFICIAL_KEY :: #load("public_key.hex", string)

Installation :: struct {
    root, packages, updater, executable, version: string,
}

Offer :: struct {
    version, file_name, url, sha256, setup_url: string,
    size: i64,
}

@(private)
Signed_Manifest :: struct {
    schema: int,
    version, channel, package_id, file_name, sha256: string,
    size: i64,
}

@(private)
GitHub_Asset :: struct {
    name, browser_download_url, state: string,
    size: i64,
}

@(private)
GitHub_Release :: struct {
    tag_name: string,
    draft, prerelease: bool,
    assets: []GitHub_Asset,
}

version :: proc() -> string {
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        return strings.trim_space(#config(CONVERSATION_TEST_PC_VERSION, VERSION))
    } else {
        return strings.trim_space(VERSION)
    }
}

@(private)
parse_stable_version :: proc(value: string) -> (number: [3]u32, ok: bool) {
    if len(value) < 5 || len(value) > 32 do return
    remaining := value
    for &part, i in number {
        dot := strings.index_byte(remaining, '.')
        if (i < 2) != (dot >= 0) do return
        digits := remaining[:dot] if dot >= 0 else remaining
        if len(digits) == 0 || len(digits) > 10 || (len(digits) > 1 && digits[0] == '0') do return
        for letter in transmute([]byte)digits {
            if letter < '0' || letter > '9' do return
        }
        parsed, valid := strconv.parse_u64(digits, 10)
        if !valid || parsed > u64(max(u32)) do return
        part = u32(parsed)
        if dot >= 0 do remaining = remaining[dot+1:]
    }
    return number, true
}

@(private)
version_is_newer :: proc(candidate, current: string) -> bool {
    left, left_ok := parse_stable_version(candidate)
    right, right_ok := parse_stable_version(current)
    if !left_ok || !right_ok do return false
    for digit, i in left {
        if digit != right[i] do return digit > right[i]
    }
    return false
}

@(private)
package_name :: proc(release_version: string) -> string {
    return fmt.tprintf("%s-%s-full.nupkg", PACKAGE_ID, release_version)
}

@(private)
asset_url :: proc(release_version, file: string) -> string {
    return fmt.tprintf("https://github.com%s%s/%s", DOWNLOAD_PATH, release_version, file)
}

@(private)
stable_assets :: proc(release: GitHub_Release, current: string) -> (version: string, size: i64) {
    if release.draft || release.prerelease || !strings.has_prefix(release.tag_name, "pc-v") do return
    candidate := release.tag_name[len("pc-v"):]
    if !version_is_newer(candidate, current) do return
    found: [3]bool
    filenames := [?]string{MANIFEST_NAME, SIGNATURE_NAME, package_name(candidate)}
    for asset in release.assets {
        if asset.state != "uploaded" do continue
        for name, i in filenames {
            if asset.name != name do continue
            if found[i] || asset.browser_download_url != asset_url(candidate, name) do return "", 0
            found[i] = true
            if i == 2 do size = asset.size
        }
    }
    if !(found[0] && found[1] && found[2]) || size <= 0 || size > PACKAGE_LIMIT do return "", 0
    return candidate, size
}

@(private)
bounded_json :: proc(body: []byte, limit: int) -> bool {
    text := string(body)
    if !utf8.valid_string(text) || strings.contains_rune(text, 0) do return false
    tokenizer := json.make_tokenizer(text, .JSON, true)
    depth := 0
    for {
        token, err := json.get_token(&tokenizer)
        if token.kind == .EOF do return err == .EOF && depth == 0
        if err != nil do return false
        #partial switch token.kind {
        case .Open_Brace, .Open_Bracket:
            depth += 1
            if depth > limit do return false
        case .Close_Brace, .Close_Bracket:
            depth -= 1
            if depth < 0 do return false
        }
    }
}

@(private)
find_release :: proc(current: string, op: Operation) -> (candidate: string, size: i64, err: string) {
    candidate = current
    for page in 1..=5 {
        body, fetch_err := read_remote(fmt.tprintf("https://api.github.com%s?per_page=100&page=%d", API_PATH, page), true, METADATA_LIMIT, op)
        if fetch_err != "" do return "", 0, fetch_err
        releases: []GitHub_Release
        if !bounded_json(body, 32) || json.unmarshal(body, &releases, .JSON, context.temp_allocator) != nil {
            return "", 0, "Could not read the Windows release list from GitHub."
        }
        for release in releases {
            newer, package_size := stable_assets(release, candidate)
            if newer != "" do candidate, size = newer, package_size
        }
        if len(releases) < 100 do return candidate if candidate != current else "", size, ""
    }
    return "", 0, "The GitHub release list exceeded the Windows update limit."
}

@(private)
verify_manifest :: proc(body, signature, key: []byte, current, expected_version: string, expected_size: i64) -> (Signed_Manifest, string) {
    if len(body) == 0 || len(body) > MANIFEST_LIMIT || !verify_signature(body, signature, key) {
        return {}, "The Windows update manifest signature could not be verified."
    }
    manifest: Signed_Manifest
    if !bounded_json(body, 1) || json.unmarshal(body, &manifest, .JSON, context.temp_allocator) != nil ||
       manifest.schema != 1 || manifest.channel != CHANNEL || manifest.package_id != PACKAGE_ID {
        return {}, "The signed Windows update manifest does not match this application or release."
    }
    _, valid_version := parse_stable_version(manifest.version)
    if !valid_version || (current != "" && !version_is_newer(manifest.version, current)) ||
       (expected_version != "" && manifest.version != expected_version) ||
       manifest.file_name != package_name(manifest.version) || !lower_hex(manifest.sha256, 64) ||
       manifest.size <= 0 || manifest.size > PACKAGE_LIMIT || (expected_size > 0 && manifest.size != expected_size) {
        return {}, "The signed Windows update manifest does not match this application or release."
    }
    return manifest, ""
}

@(private)
offer_from_manifest :: proc(manifest: Signed_Manifest, url: string) -> Offer {
    return {
        version=strings.clone(manifest.version), file_name=strings.clone(manifest.file_name),
        sha256=strings.clone(manifest.sha256), size=manifest.size, url=strings.clone(url),
        setup_url=strings.clone(fmt.tprintf("%s%s", RELEASE_URL, manifest.version)),
    }
}

destroy_offer :: proc(offer: Offer) {
    delete(offer.version)
    delete(offer.file_name)
    delete(offer.sha256)
    delete(offer.url)
    delete(offer.setup_url)
}

// A zero Offer with an empty error means no newer stable Windows release.
check :: proc(installed: Installation, cancel: Cancel = nil, data: rawptr = nil) -> (Offer, string) {
    op := Operation{cancel, data, time.tick_now(), 60*time.Second}
    if err := operation_error(op); err != "" do return {}, err
    current := installed.version if installed.version != "" else version()
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        if fixture := fixture_directory(); fixture != "" do return check_fixture(fixture, current)
        return {}, "No offline Windows update fixture was configured."
    } else {
        key, valid := public_key(OFFICIAL_KEY)
        if !valid do return {}, "The Windows update signing key is not configured."
        newer, size, list_err := find_release(current, op)
        if list_err != "" || newer == "" do return {}, list_err
        manifest, manifest_err := read_remote(asset_url(newer, MANIFEST_NAME), false, MANIFEST_LIMIT, op)
        if manifest_err != "" do return {}, manifest_err
        signature, signature_err := read_remote(asset_url(newer, SIGNATURE_NAME), false, 64, op)
        if signature_err != "" do return {}, signature_err
        verified, verify_err := verify_manifest(manifest, signature, key, current, newer, size)
        if verify_err != "" do return {}, verify_err
        return offer_from_manifest(verified, asset_url(verified.version, verified.file_name)), ""
    }
}

@(private)
lower_hex :: proc(value: string, amount: int) -> bool {
    if len(value) != amount do return false
    for octet in transmute([]byte)value {
        if !(octet >= '0' && octet <= '9') && !(octet >= 'a' && octet <= 'f') do return false
    }
    return true
}

@(private)
public_key :: proc(text: string) -> ([]byte, bool) {
    trimmed := strings.trim_space(text)
    if !lower_hex(trimmed, 128) do return nil, false
    return hex.decode(transmute([]byte)trimmed, context.temp_allocator)
}

@(private)
Ecc_Public_Blob :: struct {
    magic, coordinate_size: u32,
    coordinates: [64]byte,
}

foreign import bcrypt "system:Bcrypt.lib"

@(default_calling_convention="system", private)
foreign bcrypt {
    BCryptOpenAlgorithmProvider :: proc(handle: ^rawptr, algorithm, implementation: win.LPCWSTR, flags: u32) -> i32 ---
    BCryptCloseAlgorithmProvider :: proc(handle: rawptr, flags: u32) -> i32 ---
    BCryptImportKeyPair :: proc(handle, import_key: rawptr, kind: win.LPCWSTR, key: ^rawptr, input: [^]byte, size, flags: u32) -> i32 ---
    BCryptDestroyKey :: proc(key: rawptr) -> i32 ---
    BCryptVerifySignature :: proc(key: rawptr, padding: rawptr, digest: [^]byte, digest_size: u32, signature: [^]byte, signature_size, flags: u32) -> i32 ---
}

@(private)
verify_signature :: proc(body, signature, public_key_bytes: []byte) -> bool {
    if len(public_key_bytes) != 64 || len(signature) != 64 do return false
    ECDSA_P256_PUBLIC_MAGIC :: 0x31534345
    blob := Ecc_Public_Blob{magic=ECDSA_P256_PUBLIC_MAGIC, coordinate_size=32}
    copy(blob.coordinates[:], public_key_bytes)
    algorithm: rawptr
    if BCryptOpenAlgorithmProvider(&algorithm, win.utf8_to_wstring("ECDSA_P256"), nil, 0) != 0 do return false
    defer BCryptCloseAlgorithmProvider(algorithm, 0)
    key: rawptr
    if BCryptImportKeyPair(algorithm, nil, win.utf8_to_wstring("ECCPUBLICBLOB"), &key, cast([^]byte)&blob, size_of(blob), 0) != 0 do return false
    defer BCryptDestroyKey(key)
    hash: sha2.Context_256
    sha2.init_256(&hash)
    sha2.update(&hash, body)
    digest: [32]byte
    sha2.final(&hash, digest[:])
    return BCryptVerifySignature(key, nil, raw_data(digest[:]), len(digest), raw_data(signature), u32(len(signature)), 0) == 0
}
