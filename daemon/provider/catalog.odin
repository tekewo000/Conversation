#+build windows
package provider

import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

Model :: struct {
    id, label: string,
    efforts: []string,
    fast: bool,
}

@(private)
catalog_text_valid :: proc(text: string, limit: int) -> bool {
    if text == "" || len(text) > limit || !utf8.valid_string(text) || strings.trim_space(text) != text do return false
    for octet in transmute([]byte)text {
        if octet < ' ' || octet == 127 do return false
    }
    return true
}

@(private)
parse_catalog :: proc(body: string) -> []Model {
    object, parsed := parse_object(body)
    if !parsed do return nil
    entries, list := object["models"].(json.Array)
    if !list do return nil
    models := make([dynamic]Model, 0, min(len(entries), 128), context.temp_allocator)
    seen := make(map[string]bool, context.temp_allocator)
    for value in entries {
        item := object_field(value)
        if text_field(item, "visibility") != "list" do continue
        id, label := text_field(item, "slug"), text_field(item, "display_name")
        if !catalog_text_valid(id, 512) || !catalog_text_valid(label, 512) || seen[id] do continue
        seen[id] = true
        levels, _ := item["supported_reasoning_levels"].(json.Array)
        efforts := make([dynamic]string, 0, min(len(levels), 32), context.temp_allocator)
        for level in levels {
            effort := text_field(object_field(level), "effort")
            if !catalog_text_valid(effort, 128) || slice.contains(efforts[:], effort) do continue
            append(&efforts, effort)
            if len(efforts) == 32 do break
        }
        fast := false
        if tiers, provided := item["service_tiers"].(json.Array); provided {
            for tier in tiers {
                fast ||= text_field(object_field(tier), "id") == "priority"
            }
        } else if legacy_tiers, legacy := item["additional_speed_tiers"].(json.Array); legacy {
            for tier in legacy_tiers {
                value, _ := tier.(string)
                fast ||= value == "fast"
            }
        }
        append(&models, {id, label, efforts[:], fast})
        if len(models) == 128 do break
    }
    return models[:]
}

// On success the caller owns the catalog, including its strings.
read_catalog :: proc(directory: string, allocator := context.allocator) -> ([]Model, string) {
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil do return nil, "Could not read the ChatGPT model catalog."
    defer virtual.arena_destroy(&arena)
    context.temp_allocator = virtual.arena_allocator(&arena)
    token, err := access_token(directory)
    if err != "" do return nil, err
    headers := fmt.tprintf("Accept: application/json\r\nAuthorization: Bearer %s\r\n", token)
    http, opened := open_http(API_HOST, "/v1/models", "GET", headers, nil)
    if !opened do return nil, NETWORK_ERROR
    defer close_http(http)
    if http.status != 200 {
        body, read := read_body(http, 65536)
        code := error_code(body) if read else ""
        if http.status == 401 || code == "invalid_grant" do invalidate_access(directory, token)
        return nil, safe_http_error(http.status, code)
    }
    body, read := read_body(http, BODY_LIMIT)
    if !read do return nil, NETWORK_ERROR
    parsed := parse_catalog(body)
    if len(parsed) == 0 do return nil, "No visible models were returned for this ChatGPT account."
    models := make([]Model, len(parsed), allocator)
    for source, i in parsed {
        item := &models[i]
        item.id = strings.clone(source.id, allocator)
        item.label = strings.clone(source.label, allocator)
        item.efforts = make([]string, len(source.efforts), allocator)
        item.fast = source.fast
        for effort, j in source.efforts do item.efforts[j] = strings.clone(effort, allocator)
    }
    return models, ""
}

close_catalog :: proc(models: []Model, allocator := context.allocator) {
    for model in models {
        delete(model.id, allocator)
        delete(model.label, allocator)
        for effort in model.efforts do delete(effort, allocator)
        delete(model.efforts, allocator)
    }
    delete(models, allocator)
}
