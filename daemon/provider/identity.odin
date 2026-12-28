#+build windows
package provider

import "core:crypto/sha2"
import "core:encoding/base64"
import "core:encoding/json"
import "core:strings"
import win "core:sys/windows"

foreign import bcrypt "system:Bcrypt.lib"

@(private)
Rsa_Public_Blob :: struct {
    magic, bits, exponent_size, modulus_size, prime1_size, prime2_size: u32,
}

@(private)
Rsa_Padding :: struct {
    hash_algorithm: win.LPCWSTR,
}

@(default_calling_convention="system")
foreign bcrypt {
    BCryptOpenAlgorithmProvider :: proc(handle: ^rawptr, algorithm, implementation: win.LPCWSTR, flags: u32) -> i32 ---
    BCryptCloseAlgorithmProvider :: proc(handle: rawptr, flags: u32) -> i32 ---
    BCryptImportKeyPair :: proc(handle, import_key: rawptr, kind: win.LPCWSTR, key: ^rawptr, input: [^]byte, size, flags: u32) -> i32 ---
    BCryptDestroyKey :: proc(key: rawptr) -> i32 ---
    BCryptVerifySignature :: proc(key: rawptr, padding: ^Rsa_Padding, digest: [^]byte, digest_size: u32, signature: [^]byte, signature_size, flags: u32) -> i32 ---
}

@(private)
sha256 :: proc(value: string) -> [32]byte {
    hash: sha2.Context_256
    sha2.init_256(&hash)
    sha2.update(&hash, transmute([]byte)value)
    digest: [32]byte
    sha2.final(&hash, digest[:])
    return digest
}

@(private)
decode_url64 :: proc(value: string) -> []byte {
    result, err := base64.decode(value, base64.DEC_URL_TABLE, allocator=context.temp_allocator, options={.Strict, .No_Padding})
    return result if err == nil else nil
}

@(private)
verify_rsa_signature :: proc(data: string, modulus, exponent, signature: []byte) -> bool {
    if len(modulus) < 256 || len(modulus) > 1024 || modulus[0] == 0 ||
       len(exponent) < 1 || len(exponent) > 4 || exponent[0] == 0 || len(signature) != len(modulus) {
        return false
    }
    exp: u32
    for digit in exponent do exp = exp << 8 | u32(digit)
    if exp < 3 || exp & 1 == 0 do return false
    bits := len(modulus) * 8
    for mask := u8(128); modulus[0] & mask == 0; mask >>= 1 do bits -= 1
    if bits < 2048 do return false

    header := Rsa_Public_Blob{0x31415352, u32(bits), u32(len(exponent)), u32(len(modulus)), 0, 0}
    blob := make([]byte, size_of(header) + len(modulus) + len(exponent), context.temp_allocator)
    copy(blob, (cast([^]byte)&header)[:size_of(header)])
    copy(blob[size_of(header):], exponent)
    copy(blob[size_of(header)+len(exponent):], modulus)
    algorithm: rawptr
    if BCryptOpenAlgorithmProvider(&algorithm, win.utf8_to_wstring("RSA"), nil, 0) < 0 do return false
    defer BCryptCloseAlgorithmProvider(algorithm, 0)
    key: rawptr
    if BCryptImportKeyPair(algorithm, nil, win.utf8_to_wstring("RSAPUBLICBLOB"), &key, raw_data(blob), u32(len(blob)), 0) < 0 do return false
    defer BCryptDestroyKey(key)
    digest := sha256(data)
    padding := Rsa_Padding{win.utf8_to_wstring("SHA256")}
    BCRYPT_PAD_PKCS1 :: u32(2)
    return BCryptVerifySignature(key, &padding, raw_data(digest[:]), len(digest), raw_data(signature), u32(len(signature)), BCRYPT_PAD_PKCS1) == 0
}

@(private)
find_signing_key :: proc(jwks: json.Object, kid: string) -> json.Object {
    keys, _ := jwks["keys"].(json.Array)
    key: json.Object
    for entry in keys {
        candidate := object_field(entry)
        if text_field(candidate, "kid") != kid do continue
        if key != nil do return nil
        key = candidate
    }
    if text_field(key, "kty") != "RSA" do return nil
    if _, exists := key["alg"]; exists && text_field(key, "alg") != "RS256" do return nil
    if _, exists := key["use"]; exists && text_field(key, "use") != "sig" do return nil
    if value, exists := key["key_ops"]; exists {
        operations, _ := value.(json.Array)
        verify := false
        for entry in operations {
            operation, _ := entry.(string)
            if operation == "verify" do verify = true
        }
        if !verify do return nil
    }
    return key
}

@(private)
valid_claims :: proc(claims: json.Object, client, nonce, selected_subject: string, now: i64) -> bool {
    if text_field(claims, "iss") != ISSUER do return false
    audience, _ := claims["aud"].(string)
    matches := audience == client
    if audiences, is_array := claims["aud"].(json.Array); is_array {
        for entry in audiences {
            name, _ := entry.(string)
            if name == client do matches = true
        }
        if len(audiences) > 1 && text_field(claims, "azp") != client do return false
    }
    if !matches do return false
    if _, exists := claims["azp"]; exists && text_field(claims, "azp") != client do return false
    expires, exp_ok := claims["exp"].(i64)
    issued, iat_ok := claims["iat"].(i64)
    if !exp_ok || !iat_ok || expires <= now - 5 || issued > now + 5 || expires <= issued do return false
    if value, exists := claims["nbf"]; exists {
        not_before, integer := value.(i64)
        if !integer || not_before > now + 5 do return false
    }
    subject := text_field(claims, "sub")
    return strings.trim_space(subject) != "" &&
           (selected_subject == "" || subject == selected_subject) &&
           (nonce == "" || text_field(claims, "nonce") == nonce)
}

@(private)
verify_id_token :: proc(token: string, jwks: json.Object, client, nonce, subject: string, now: i64) -> (json.Object, bool) {
    if len(token) == 0 || len(token) > 65536 || client == "" do return nil, false
    parts := strings.split(token, ".", context.temp_allocator)
    if len(parts) != 3 do return nil, false
    header, parsed := parse_object(string(decode_url64(parts[0])))
    if !parsed || text_field(header, "alg") != "RS256" do return nil, false
    if _, exists := header["crit"]; exists do return nil, false
    if _, exists := header["b64"]; exists do return nil, false
    kid := text_field(header, "kid")
    if kid == "" do return nil, false
    key := find_signing_key(jwks, kid)
    if key == nil do return nil, false
    modulus := decode_url64(text_field(key, "n"))
    exponent := decode_url64(text_field(key, "e"))
    signature := decode_url64(parts[2])
    if !verify_rsa_signature(token[:len(parts[0])+1+len(parts[1])], modulus, exponent, signature) do return nil, false
    claims, claims_ok := parse_object(string(decode_url64(parts[1])))
    if !claims_ok || !valid_claims(claims, client, nonce, subject, now) do return nil, false
    return claims, true
}
