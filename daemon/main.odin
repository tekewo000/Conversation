package main

import db "../core"
import "gitbackup"
import "provider"
import "rag"
import "core:crypto"
import "core:encoding/uuid"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import win "core:sys/windows"

#assert(ODIN_OS == .Windows && ODIN_ARCH == .amd64)
#assert(#config(CONVERSATION_PC_CIPHER, false) && #config(CONVERSATION_ENCRYPTION_REQUIRED, false),
        "Build the PC host with scripts/build-pc.ps1 so encrypted storage is required.")

USAGE :: "conversationd --login | --pair | --github-token PERSON_ID | --serve --model MODEL [--person PERSON_ID] [--memory-model MODEL] [--listen 127.0.0.1:48650] [--assets DIR] [--data DIR]"

allowed_endpoint :: proc(value: string) -> (net.Endpoint, bool) {
    endpoint, ok := net.parse_endpoint(value)
    ip, ip4 := endpoint.address.(net.IP4_Address)
    // LAN and wildcard listeners are intentionally unsupported.
    return endpoint, ok && ip4 && (ip == net.IP4_Loopback || (ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127))
}

pair :: proc(path: string) -> string {
    if !os.exists(path) {
        context.random_generator = crypto.random_generator()
        token := uuid.to_string(uuid.generate_v4())
        defer delete(token)
        if !store_secret(path, transmute([]byte)token) do return "Unable to save device token."
    }
    token := load_secret(path)
    defer delete(token)
    if len(token) != 36 do return "Unable to read device token."
    defer crypto.zero_explicit(raw_data(token), len(token))
    // Only this explicit command prints the secret. Serve logs never contain it.
    fmt.println(string(token))
    return ""
}

run :: proc(args: []string) -> string {
    if len(args) < 1 do return USAGE
    mode := args[0]
    if mode != "--login" && mode != "--pair" && mode != "--serve" && mode != "--github-token" do return USAGE
    directory, model, memory_model, assets, person := "", "", "", "", ""
    start := 1
    if mode == "--github-token" {
        if len(args) <= 1 || !db.person_uuid_valid(args[1]) do return USAGE
        person = args[1]
        start = 2
    }
    if (len(args)-start)%2 != 0 do return USAGE
    address := "127.0.0.1:48650"
    for i := start; i < len(args); i += 2 {
        value := args[i+1]
        if value == "" || strings.has_prefix(value, "--") do return USAGE
        switch args[i] {
        case "--data": directory = value
        case "--model": model = value
        case "--memory-model": memory_model = value
        case "--assets": assets = value
        case "--listen": address = value
        case "--person":
            if mode != "--serve" || !db.person_uuid_valid(value) do return USAGE
            person = value
        case: return USAGE
        }
    }
    if directory == "" {
        local := os.get_env("LOCALAPPDATA", context.temp_allocator)
        if local == "" do return "Set --data to a private directory."
        directory = fmt.tprintf("%s/Conversation/Daemon", local)
    }
    dir := strings.clone(directory)
    defer delete(dir)
    endpoint, valid := allowed_endpoint(address)
    if !valid do return "Choose a loopback or Tailscale IPv4 address and port."
    if mode == "--serve" && model == "" do return USAGE
    if !os.exists(dir) && os.mkdir_all(dir) != nil do return "Cannot create data directory."
    lock := lock_directory(dir)
    if lock == win.INVALID_HANDLE_VALUE do return "Data directory is locked or not writable."
    defer win.CloseHandle(lock)
    token_path := fmt.tprintf("%s/device.dpapi", dir)
    if mode == "--pair" do return pair(token_path)
    if mode == "--login" do return provider.login(dir)
    if mode == "--github-token" {
        if _, ok := receipt(fmt.tprintf("%s/migration.dpapi", person_dir(dir, person))); !ok {
            return "Complete migration for this person before configuring their GitHub token."
        }
        return configure_github_token(dir, person)
    }
    token := load_secret(token_path)
    defer delete(token)
    if len(token) != 36 do return "Run --pair to get the device token first."
    defer crypto.zero_explicit(raw_data(token), len(token))
    host := Host{
        directory=dir, model=model, memory_model=memory_model if memory_model != "" else model,
        token=string(token), request=chatgpt,
        backup_results=make(map[string]Backup_Response),
    }
    defer {
        for id in host.backup_results do delete(id)
        delete(host.backup_results)
        delete(host.person_id)
        clear_manifest_cache(&host.upload_manifest)
    }
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        if endpoint.address.(net.IP4_Address) != net.IP4_Loopback || model != "offline-test" {
            return "Offline test build requires loopback and --model offline-test."
        }
        host.request = offline_request
    } else {
        if !provider.ready(dir) do return "Run --login to connect ChatGPT first."
    }
    listener, err := net.listen_tcp(endpoint)
    if err != nil do return "Cannot bind listening socket."
    defer net.close(listener)
    selected := fmt.tprintf("%s/%s", dir, SELECTED_FILE)
    if person == "" && os.exists(selected) {
        saved := load_secret(selected)
        defer delete(saved)
        if !db.person_uuid_valid(string(saved)) do return "Cannot read the selected person."
        host.person_id = strings.clone(string(saved))
    } else {
        host.person_id = strings.clone(person)
    }
    if host.person_id != "" {
        if _, ok := receipt(fmt.tprintf("%s/migration.dpapi", person_dir(dir, host.person_id))); !ok do return "The selected person has not completed migration."
    }
    host.storage_ready = open_host_storage(&host, host.person_id)
    if !host.storage_ready do return "Cannot open encrypted conversation database. Check the Windows account and data key."
    defer db.conversation_close()
    if person != "" && !write_atomic(selected, transmute([]byte)person, true, true) {
        return "Cannot save the selected person."
    }
    if assets == "" {
        parent, path_err := os.get_executable_directory(context.temp_allocator)
        if path_err != nil do return "Cannot locate the PC host directory."
        assets = fmt.tprintf("%s/assets", parent)
    }
    host.semantic = rag.open(&host.index, assets)
    defer if host.semantic do rag.close(&host.index)
    if !host.semantic do fmt.eprintln("Semantic model unavailable. Using lexical retrieval.")
    bound, bind_err := net.bound_endpoint(listener)
    if bind_err != nil do return "Cannot read listening port."
    host.endpoint = net.endpoint_to_string(bound, context.allocator)
    defer delete(host.endpoint)
    fmt.printf("conversationd ready port=%d semantic=%t\n", bound.port, host.semantic)
    listen(&host, listener)
    return "Listener stopped."
}

configure_github_token :: proc(dir, person: string) -> string {
    input: [257]byte
    defer crypto.zero_explicit(&input, len(input))
    size := 0
    for size < len(input) {
        n, err := os.read(os.stdin, input[size:size+1])
        if n == 0 || err != nil || input[size] == '\n' do break
        size += 1
    }
    if size > 0 && input[size-1] == '\r' do size -= 1
    if !gitbackup.configure(person_dir(dir, person), person, input[:size]) do return "Cannot configure GitHub backup. Use one personal access token on stdin for an imported private repository."
    fmt.println("GitHub backup credential saved for the person.")
    return ""
}

main :: proc() {
    if len(os.args) == 2 && os.args[1] == "--help" { fmt.println(USAGE); return }
    if err := run(os.args[1:]); err != "" {
        fmt.eprintln(err)
        os.exit(1)
    }
}
