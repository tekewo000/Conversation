package main

import "desktop"
import "provider"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "core:thread"

// Desktop callbacks and the normal CLI use the same Host. Settings changes
// never touch the active SQLite connection or restart an in-flight request.
Desktop_State :: struct {
    host: ^Host,
    gate: sync.Mutex,
    person, assets, address_file: string,
    addresses: []string,
    authenticated, configured, starting, running, stopping: bool,
    loaded_catalog: bool,
    endpoint: net.Endpoint,
    listener: net.TCP_Socket,
    worker: ^thread.Thread,
    start_ready: sync.Sema,
    failure: string,
    updates: Desktop_Updates,
}

has_saved_settings :: proc(h: ^Host) -> bool {
    revision := preferences_revision(h)
    defer delete(revision)
    return revision != ""
}

activate_existing_window :: proc() -> bool {
    window := win.FindWindowW(win.utf8_to_wstring("Conversation.Daemon.Desktop"), nil)
    if window == nil do return false
    return bool(win.PostMessageW(window, win.WM_COMMAND, 201, 0))
}

local_addresses :: proc() -> []string {
    ips := make([dynamic]string, context.temp_allocator)
    when !#config(CONVERSATION_OFFLINE_TEST, false) {
        // Read the NUL-terminated names at their actual length. Some Wintun
        // adapters return empty names when decoded as fixed 256-unit buffers.
        size := u32(16384)
        for _ in 0..<3 {
            buf := make([]byte, size, context.temp_allocator)
            first := cast(^win.IP_Adapter_Addresses)raw_data(buf)
            rc := win.GetAdaptersAddresses(.IPv4, {.Skip_Anycast, .Skip_Multicast, .Skip_DNS_Server}, nil, first, &size)
            if rc == 111 do continue // ERROR_BUFFER_OVERFLOW
            if rc != 0 do break
            for adapter := first; adapter != nil; adapter = adapter.Next {
                if adapter.OperStatus != .Up do continue
                name, _ := win.wstring_to_utf8(adapter.FriendlyName)
                description, _ := win.wstring_to_utf8(adapter.Description)
                if !strings.equal_fold(name, "Tailscale") && !strings.equal_fold(description, "Tailscale Tunnel") {
                    continue
                }
                for lease := adapter.FirstUnicastAddress; lease != nil; lease = lease.Next {
                    ptr := lease.Address.lpSockaddr
                    if ptr == nil || ptr.sa_family != u16(win.AF_INET) do continue
                    addr := cast(^win.sockaddr_in)ptr
                    ip := net.IP4_Address(transmute([4]byte)addr.sin_addr)
                    if ip[0] != 100 || ip[1] < 64 || ip[1] > 127 do continue
                    address := net.address_to_string(ip)
                    if !slice.contains(ips[:], address) do append(&ips, address)
                }
            }
            break
        }
    }
    append(&ips, "127.0.0.1")
    return ips[:]
}

gui_snapshot :: proc(data: rawptr, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    revision := preferences_revision(ui.host)
    defer delete(revision)
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    status := "未接続"
    if ui.running {
        status = "稼働中"
    } else if ui.starting {
        status = "起動中"
    } else if ui.authenticated {
        status = "待機中"
    }
    snapshot := desktop.Host_Status{
        running=ui.running, configured=ui.configured && ui.authenticated && revision != "",
        authenticated=ui.authenticated, ipv4=net.address_to_string(ui.endpoint.address, allocator),
        status=status, port=ui.endpoint.port, addresses=ui.addresses, settings_revision=revision,
    }
    update_snapshot(ui, &snapshot)
    bytes, err := json.marshal(snapshot, allocator=allocator)
    return string(bytes) if err == nil else ""
}

gui_token :: proc(data: rawptr, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    return strings.clone(ui.host.token, allocator)
}

gui_login :: proc(data: rawptr, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    when !#config(CONVERSATION_OFFLINE_TEST, false) {
        sync.mutex_lock(&ui.gate)
        stopping := ui.stopping
        sync.mutex_unlock(&ui.gate)
        if stopping do return ""
        err := provider.login(ui.host.directory)
        if err != "" do return strings.clone(err, allocator)
    }
    sync.mutex_lock(&ui.gate)
    ui.authenticated = true
    ui.loaded_catalog = false
    sync.mutex_unlock(&ui.gate)
    return ""
}

gui_response :: proc(result, err: string, allocator: mem.Allocator) -> string {
    defer if result != "" do delete(result)
    if err == "" do return strings.clone(result, allocator)
    encoded, _ := json.marshal(struct {error: string}{err}, allocator=allocator)
    return string(encoded)
}

gui_preferences :: proc(data: rawptr, refresh: bool, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    sync.mutex_lock(&ui.gate)
    load := !ui.loaded_catalog || refresh
    sync.mutex_unlock(&ui.gate)
    result, err := preferences_read(ui.host, load)
    when !#config(CONVERSATION_OFFLINE_TEST, false) {
        // Catalog requests can invalidate a revoked session. Let the user
        // sign in again without having to quit the notification area host.
        if load && !provider.ready(ui.host.directory) {
            sync.mutex_lock(&ui.gate)
            ui.authenticated = false
            ui.loaded_catalog = false
            sync.mutex_unlock(&ui.gate)
            return gui_response(result, "ChatGPT にもう一度ログインしてください。", allocator)
        }
    }
    if err == "" {
        sync.mutex_lock(&ui.gate)
        ui.loaded_catalog = true
        sync.mutex_unlock(&ui.gate)
    }
    return gui_response(result, err, allocator)
}

gui_save :: proc(data: rawptr, body: string, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    result, err := preferences_save(ui.host, body)
    return gui_response(result, err, allocator)
}

publish_listener :: proc(ui: ^Desktop_State, listener: net.TCP_Socket, bound: net.Endpoint) -> string {
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    if ui.stopping do return "終了しています。"
    address := net.endpoint_to_string(bound)
    if !write_atomic(ui.address_file, transmute([]byte)address, replace=true) {
        return "接続先の保存に失敗しました。"
    }
    ui.listener = listener
    ui.endpoint = bound
    ui.running = true
    ui.configured = true
    ui.starting = false
    sync.sema_post(&ui.start_ready)
    return ""
}

release_listener :: proc(ui: ^Desktop_State, listener: net.TCP_Socket) {
    if ui != nil {
        sync.mutex_lock(&ui.gate)
        defer sync.mutex_unlock(&ui.gate)
        // The exit callback closes the listener to wake the accept loop.
        if ui.running && ui.stopping do return
        ui.running = false
    }
    net.close(listener)
}

gui_serve :: proc(ui: ^Desktop_State) {
    failure := serve_host(ui.host, ui.endpoint, ui.person, ui.assets, ui)
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    ui.failure = failure
    if ui.starting {
        ui.starting = false
        sync.sema_post(&ui.start_ready)
    }
    ui.running = false
}

gui_start :: proc(data: rawptr, ipv4: string, allocator: mem.Allocator) -> string {
    ui := cast(^Desktop_State)data
    if !has_saved_settings(ui.host) do return "返答と記憶整理のモデルを選んで設定を保存してください。"
    if !slice.contains(ui.addresses, ipv4) do return "この PC で利用できるアドレスを選んでください。"
    ip, ok := net.parse_ip4_address(ipv4)
    if !ok do return "接続先が無効です。"
    {
        sync.mutex_lock(&ui.gate)
        defer sync.mutex_unlock(&ui.gate)
        if !ui.authenticated do return "先に ChatGPT にログインしてください。"
        if ui.stopping || ui.starting || ui.running || ui.updates.state == "applying" do return ""
        if ui.worker != nil {
            if !thread.is_done(ui.worker) do return "ホストの停止を待っています。"
            thread.destroy(ui.worker)
            ui.worker = nil
        }
        ui.endpoint.address = ip
        ui.failure = ""
        ui.starting = true
        ui.worker = thread.create_and_start_with_poly_data(ui, gui_serve, name="Conversation host")
        if ui.worker == nil {
            ui.starting = false
            return "ホストを開始できませんでした。"
        }
    }
    sync.sema_wait(&ui.start_ready)
    sync.mutex_lock(&ui.gate)
    defer sync.mutex_unlock(&ui.gate)
    if ui.running do return ""
    if ui.failure == "Cannot bind listening socket." do return "接続先を開けません。Tailscale とポートの使用状況を確認してください。"
    return strings.clone(ui.failure, allocator)
}

gui_shutdown :: proc(data: rawptr) {
    ui := cast(^Desktop_State)data
    {
        sync.mutex_lock(&ui.gate)
        defer sync.mutex_unlock(&ui.gate)
        if ui.stopping do return
        ui.stopping = true
        if ui.running do net.close(ui.listener)
    }
    provider.cancel_login()
    sync.sema_post(&ui.updates.wake)
}

run_desktop :: proc(h: ^Host, tray_only: bool, address, person, assets: string) -> string {
    ui := Desktop_State{host=h, person=person, assets=assets}
    ui.address_file = fmt.aprintf("%s/listen-address.txt", h.directory)
    defer delete(ui.address_file)
    // The window thread regularly clears its temporary allocator.
    addresses := local_addresses()
    ui.addresses = make([]string, len(addresses))
    defer delete(ui.addresses)
    for ip, i in addresses do ui.addresses[i] = strings.clone(ip)
    defer for ip in ui.addresses do delete(ip)
    ui.endpoint = {net.IP4_Loopback, 48650}
    ui.endpoint.address = net.parse_ip4_address(ui.addresses[0]) or_else net.IP4_Loopback
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        ui.authenticated = true
    } else {
        ui.authenticated = provider.ready(h.directory)
    }
    if address != "" {
        ui.endpoint, _ = allowed_endpoint(address)
        ui.configured = slice.contains(ui.addresses, net.address_to_string(ui.endpoint.address))
        if !ui.configured do return "指定したアドレスがこの PC にありません。"
    } else if safe_file(ui.address_file) {
        saved, err := os.read_entire_file(ui.address_file, context.temp_allocator)
        if err == nil {
            ep, valid := allowed_endpoint(string(saved))
            if valid && slice.contains(ui.addresses, net.address_to_string(ep.address)) {
                ui.endpoint = ep
                ui.configured = true
            }
        }
    }
    begin_updates(&ui, tray_only)
    desktop.run(desktop.API{
        user_data=&ui, tray_only=tray_only && ui.authenticated && ui.configured && has_saved_settings(h),
        snapshot=gui_snapshot, start_host=gui_start, login=gui_login,
        device_token=gui_token, preferences=gui_preferences, save_preferences=gui_save,
        github_people=gui_github_people, github_configure=gui_github_configure,
        github_backup=gui_github_backup,
        update=gui_update, shutdown=gui_shutdown,
    })
    gui_shutdown(&ui)
    finish_updates(&ui)
    if ui.worker != nil {
        interrupt_clients(h)
        thread.join(ui.worker)
        thread.destroy(ui.worker)
    }
    return ""
}
