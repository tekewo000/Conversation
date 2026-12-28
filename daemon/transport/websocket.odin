package transport

import "core:crypto/legacy/sha1"
import "core:crypto"
import "core:crypto/hmac"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:unicode/utf8"

// A 64 KiB message may expand by 6x when JSON-escaped. Bound the entire
// command, not just individual frames. Native clients only, no extensions.
MAX_COMMAND :: 6*65536 + 1024
send_all :: proc(s: net.TCP_Socket, data: []byte) -> bool {
    rest := data
    for len(rest) > 0 {
        n, err := net.send_tcp(s, rest)
        if err != nil || n <= 0 do return false
        rest = rest[n:]
    }
    return true
}

read_all :: proc(s: net.TCP_Socket, data: []byte) -> bool {
    rest := data
    for len(rest) > 0 {
        n, err := net.recv_tcp(s, rest)
        if err != nil || n <= 0 do return false
        rest = rest[n:]
    }
    return true
}

Auth :: enum { None, Legacy, Mutual }
Nonce_Consumer :: proc(nonce: string, seconds: i64, data: rawptr) -> bool

proof :: proc(value, token, endpoint: string) -> (nonce: string, seconds: i64, response: string) {
    prefix :: "Conversation "
    if !strings.has_prefix(value, prefix) || len(value) != len(prefix)+129 || value[len(prefix)+64] != ':' do return
    nonce = value[len(prefix):len(prefix)+64]
    signed := value[len(prefix)+65:]
    for c in value[len(prefix):] {
        if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') && c != ':' do return "", 0, ""
    }
    nonce_bytes, valid_nonce := hex.decode(transmute([]byte)nonce, context.temp_allocator)
    signed_bytes, valid_signature := hex.decode(transmute([]byte)signed, context.temp_allocator)
    input := fmt.tprintf("Conversation.pc.v1\nclient\n%s\n%s", nonce, endpoint)
    if !valid_nonce || !valid_signature || !hmac.verify(.SHA256, signed_bytes, transmute([]byte)input, transmute([]byte)token) do return "", 0, ""
    for c in nonce_bytes[:8] do seconds = (seconds << 8) | i64(c)
    server_input := fmt.tprintf("Conversation.pc.v1\nserver\n%s\n%s", nonce, endpoint)
    signature: [32]byte
    hmac.sum(.SHA256, signature[:], transmute([]byte)server_input, transmute([]byte)token)
    return nonce, seconds, string(hex.encode(signature[:], context.temp_allocator))
}

upgrade :: proc(s: net.TCP_Socket, token, endpoint: string, consume_nonce: Nonce_Consumer, data: rawptr) -> Auth {
    header: [4096]byte
    size := 0
    for {
        if size == len(header) do return .None
        n, err := net.recv_tcp(s, header[size:])
        if err != nil || n <= 0 do return .None
        size += n
        end := strings.index(string(header[:size]), "\r\n\r\n")
        if end >= 0 {
            if end + 4 != size do return .None
            break
        }
    }
    lines := strings.split(string(header[:size-4]), "\r\n", context.temp_allocator)
    if len(lines) < 2 || lines[0] != "GET /v1 HTTP/1.1" do return .None
    key: string
    authorization: string
    connection, websocket, version := false, false, false
    host: string
    for line in lines[1:] {
        colon := strings.index_byte(line, ':')
        if colon <= 0 do return .None
        name, value := line[:colon], strings.trim_space(line[colon+1:])
        switch {
        case strings.equal_fold(name, "Authorization"):
            if authorization != "" || value == "" do return .None
            authorization = value
        case strings.equal_fold(name, "Host"):
            if host != "" || value == "" do return .None
            host = value
        case strings.equal_fold(name, "Upgrade"): websocket = strings.equal_fold(value, "websocket")
        case strings.equal_fold(name, "Connection"):
            for part in strings.split(value, ",", context.temp_allocator) {
                if strings.equal_fold(strings.trim_space(part), "Upgrade") do connection = true
            }
        case strings.equal_fold(name, "Sec-WebSocket-Version"): version = value == "13"
        case strings.equal_fold(name, "Sec-WebSocket-Key"):
            if key != "" || len(value) != 24 do return .None
            decoded, err := base64.decode(value, allocator=context.temp_allocator)
            if err != nil || len(decoded) != 16 do return .None
            key = value
        case strings.equal_fold(name, "Origin"), strings.equal_fold(name, "Transfer-Encoding"), strings.equal_fold(name, "Content-Length"):
            return .None
        }
    }
    if host == "" || !websocket || !connection || !version || key == "" do return .None
    extra := ""
    auth := Auth.Legacy
    if crypto.compare_constant_time(transmute([]byte)authorization, transmute([]byte)fmt.tprintf("Bearer %s", token)) != 1 {
        if host != endpoint do return .None
        nonce, seconds, signature := proof(authorization, token, endpoint)
        if signature == "" || !consume_nonce(nonce, seconds, data) do return .None
        extra = fmt.tprintf("X-Conversation-Proof: %s\r\n", signature)
        auth = .Mutual
    }
    // RFC 6455 Sec-WebSocket-Accept. Authentication is checked separately above.
    input := fmt.tprintf("%s258EAFA5-E914-47DA-95CA-C5AB0DC85B11", key)
    digest: [20]byte
    hash: sha1.Context
    sha1.init(&hash)
    sha1.update(&hash, transmute([]byte)input)
    sha1.final(&hash, digest[:])
    accept := base64.encode(digest[:], allocator=context.temp_allocator)
    response := fmt.tprintf("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n%s\r\n", accept, extra)
    return auth if send_all(s, transmute([]byte)response) else .None
}

frame :: proc(s: net.TCP_Socket, body: string, opcode: byte = 1) -> bool {
    h: [10]byte
    h[0] = 0x80 | opcode
    n := len(body)
    extra := 0 if n < 126 else (2 if n <= 65535 else 8)
    h[1] = byte(n) if extra == 0 else (126 if extra == 2 else 127)
    for i in 0..<extra do h[2+i] = byte(u64(n) >> uint(8*(extra-i-1)))
    if n <= 4096 {
        packet: [4106]byte
        copy(packet[:], h[:2+extra])
        copy(packet[2+extra:], transmute([]byte)body)
        return send_all(s, packet[:2+extra+n])
    }
    return send_all(s, h[:2+extra]) && send_all(s, transmute([]byte)body)
}

request_frame :: proc(s: net.TCP_Socket) -> string {
    fragments := strings.builder_make(context.temp_allocator)
    continuing := false
    for _ in 0..<128 {
        h: [2]byte
        if !read_all(s, h[:]) || h[1]&128 == 0 || h[0]&0x70 != 0 do return ""
        final, opcode := h[0]&128 != 0, h[0]&15
        control := opcode >= 8
        if control {
            if !final || opcode > 10 do return ""
        } else if opcode != (0 if continuing else 1) {
            return ""
        }
        n := int(h[1]&127)
        if control && n > 125 do return ""
        if n == 126 {
            ext: [2]byte
            if !read_all(s, ext[:]) do return ""
            n = 256*int(ext[0])+int(ext[1])
            if n < 126 do return ""
        } else if n == 127 {
            ext: [8]byte
            if !read_all(s, ext[:]) do return ""
            n = 0
            for b in ext {
                n = 256*n+int(b)
                if n > MAX_COMMAND do return ""
            }
            if n < 65536 do return ""
        }
        if !control && n > MAX_COMMAND-strings.builder_len(fragments) do return ""
        mask: [4]byte
        data := make([]byte, n, context.temp_allocator)
        if !read_all(s, mask[:]) || !read_all(s, data) do return ""
        for &b, i in data do b ~= mask[i%4]
        if opcode == 8 do return ""
        if opcode == 10 do continue
        if opcode == 9 {
            if !frame(s, string(data), 10) do return ""
            continue
        }
        text := string(data)
        if continuing || !final {
            if written, err := strings.write_bytes(&fragments, data); err != nil || written != n do return ""
            continuing = true
            if !final do continue
            text = strings.to_string(fragments)
        }
        return text if utf8.valid_string(text) else ""
    }
    return ""
}
