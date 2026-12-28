package rag

import "core:math"
import "core:path/filepath"
import win "core:sys/windows"

// ONNX Runtime C API v23. The skipped fields preserve the pointer order in
// onnxruntime_c_api.h. The CPU runtime is loaded only for enabled PC RAG.
Ort_API :: struct {
    _error_functions: [3]rawptr,
    create_env: proc "c" (severity: i32, name: cstring, out: ^rawptr) -> rawptr,
    _env_options: [3]rawptr,
    create_session: proc "c" (env: rawptr, path: win.wstring, options: rawptr, out: ^rawptr) -> rawptr,
    _session_from_array: rawptr,
    run: proc "c" (session, options: rawptr, input_names: [^]cstring, inputs: [^]rawptr,
                  input_count: uint, output_names: [^]cstring, output_count: uint, outputs: [^]rawptr) -> rawptr,
    create_options: proc "c" (out: ^rawptr) -> rawptr,
    _unused_options: [6]rawptr,
    disable_mem_pattern: proc "c" (options: rawptr) -> rawptr,
    _more_options: [5]rawptr,
    set_graph_optimization_level: proc "c" (options: rawptr, level: i32) -> rawptr,
    set_intra_op_threads: proc "c" (options: rawptr, count: i32) -> rawptr,
    _session_metadata: [24]rawptr,
    create_tensor: proc "c" (memory, data: rawptr, bytes: uint, shape: [^]i64,
                           dimensions: uint, kind: i32, out: ^rawptr) -> rawptr,
    _is_tensor: rawptr,
    tensor_data: proc "c" (tensor: rawptr, data: ^rawptr) -> rawptr,
    _tensor_metadata: [8]rawptr,
    element_type: proc "c" (shape: rawptr, out: ^i32) -> rawptr,
    dimension_count: proc "c" (shape: rawptr, out: ^uint) -> rawptr,
    dimensions: proc "c" (shape: rawptr, out: [^]i64, count: uint) -> rawptr,
    _more_shape_info: [2]rawptr,
    type_and_shape: proc "c" (tensor: rawptr, out: ^rawptr) -> rawptr,
    _other_type_info: [3]rawptr,
    create_cpu_memory: proc "c" (allocator, memory_type: i32, out: ^rawptr) -> rawptr,
    _unused_memory_and_value: [22]rawptr,
    release_env: proc "c" (env: rawptr),
    release_status: proc "c" (status: rawptr),
    release_memory: proc "c" (memory: rawptr),
    release_session: proc "c" (session: rawptr),
    release_value: proc "c" (value: rawptr),
    _unused_release: [2]rawptr,
    release_shape: proc "c" (shape: rawptr),
    release_options: proc "c" (options: rawptr),
    _other_api: [29]rawptr,
    add_config: proc "c" (options: rawptr, key, value: cstring) -> rawptr,
}

Ort_API_Base :: struct {
    api: proc "c" (version: u32) -> ^Ort_API,
    version: proc "c" () -> cstring,
}

Model :: struct {
    library: win.HMODULE,
    api: ^Ort_API,
    env, session, cpu_memory: rawptr,
}

VEC_DIM :: 256
VECTOR_LANES :: 4
Vector_Lane :: #simd [VECTOR_LANES]f32
Vector :: [VEC_DIM / VECTOR_LANES]Vector_Lane

ort_ok :: #force_inline proc(model: ^Model, status: rawptr) -> bool {
    if status == nil do return true
    model.api.release_status(status)
    return false
}

open_model :: proc(model: ^Model, assets: string) -> (ok: bool) {
    defer if !ok do close_model(model)
    dll_path, join_error := filepath.join({assets, "onnxruntime.dll"})
    if join_error != nil do return false
    defer delete(dll_path)
    absolute_dll, path_error := filepath.abs(dll_path)
    if path_error != nil do return false
    defer delete(absolute_dll)
    dll_name := win.utf8_to_wstring(absolute_dll, context.allocator)
    if dll_name == nil do return false
    defer free(rawptr(dll_name))
    model.library = win.LoadLibraryExW(dll_name, nil, {.LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR, .LOAD_LIBRARY_SEARCH_SYSTEM32})
    if model.library == nil do return false
    get_api := cast(proc "c" () -> ^Ort_API_Base)win.GetProcAddress(model.library, "OrtGetApiBase")
    if get_api == nil do return false
    base := get_api()
    if base == nil do return false
    model.api = base.api(23)
    if model.api == nil do return false
    api := model.api
    if !ort_ok(model, api.create_env(3, "conversation-rag", &model.env)) do return false
    if !ort_ok(model, api.create_cpu_memory(0, 0, &model.cpu_memory)) do return false
    options: rawptr
    if !ort_ok(model, api.create_options(&options)) do return false
    defer api.release_options(options)
    if !ort_ok(model, api.set_intra_op_threads(options, 2)) ||
       !ort_ok(model, api.set_graph_optimization_level(options, 99)) ||
       !ort_ok(model, api.disable_mem_pattern(options)) ||
       !ort_ok(model, api.add_config(options, "session.intra_op.allow_spinning", "0")) {
        return false
    }
    path, model_path_error := filepath.join({assets, "ruri-q8.onnx"})
    if model_path_error != nil do return false
    defer delete(path)
    wide_path := win.utf8_to_wstring(path, context.allocator)
    if wide_path == nil do return false
    defer free(rawptr(wide_path))
    return ort_ok(model, api.create_session(model.env, wide_path, options, &model.session))
}

close_model :: proc(model: ^Model) {
    if model.session != nil do model.api.release_session(model.session)
    if model.cpu_memory != nil do model.api.release_memory(model.cpu_memory)
    if model.env != nil do model.api.release_env(model.env)
    if model.library != nil do win.FreeLibrary(model.library)
    model^ = {}
}

embed :: proc(model: ^Model, tokenizer: ^Tokenizer, text: string) -> (vector: Vector, ok: bool) {
    if model.session == nil do return {}, false
    ids: [TOKEN_LIMIT]i64
    count, tokenized := tokenize(tokenizer, text, &ids)
    if !tokenized do return {}, false
    masks: [TOKEN_LIMIT]i64
    for &mask in masks[:count] do mask = 1
    shape := [2]i64{1, i64(count)}
    inputs: [2]rawptr
    api := model.api
    bytes := uint(count*size_of(i64))
    ONNX_INT64 :: 7
    if !ort_ok(model, api.create_tensor(model.cpu_memory, &ids, bytes, &shape[0], 2, ONNX_INT64, &inputs[0])) {
        return {}, false
    }
    defer api.release_value(inputs[0])
    if !ort_ok(model, api.create_tensor(model.cpu_memory, &masks, bytes, &shape[0], 2, ONNX_INT64, &inputs[1])) {
        return {}, false
    }
    defer api.release_value(inputs[1])
    input_names := [2]cstring{"input_ids", "attention_mask"}
    output_names := [1]cstring{"last_hidden_state"}
    result: rawptr
    if !ort_ok(model, api.run(model.session, nil, &input_names[0], &inputs[0], 2, &output_names[0], 1, &result)) {
        return {}, false
    }
    defer api.release_value(result)
    return pool_tokens(model, result, count)
}

pool_tokens :: proc(model: ^Model, result: rawptr, count: int) -> (vector: Vector, ok: bool) {
    api := model.api
    tensor_shape, data: rawptr
    if !ort_ok(model, api.type_and_shape(result, &tensor_shape)) do return {}, false
    defer api.release_shape(tensor_shape)
    shape: [3]i64
    rank: uint
    kind: i32
    ONNX_FLOAT :: 1
    expected := [3]i64{1, i64(count), VEC_DIM}
    if !ort_ok(model, api.dimension_count(tensor_shape, &rank)) || rank != 3 ||
       !ort_ok(model, api.dimensions(tensor_shape, &shape[0], rank)) ||
       shape != expected ||
       !ort_ok(model, api.element_type(tensor_shape, &kind)) || kind != ONNX_FLOAT ||
       !ort_ok(model, api.tensor_data(result, &data)) || data == nil {
        return {}, false
    }
    rows := ([^]Vector)(data)[:count]
    average := Vector_Lane{1/f32(count), 1/f32(count), 1/f32(count), 1/f32(count)}
    for &row in rows {
        for i in 0..<len(vector) do vector[i] += row[i] * average
    }
    norm: f64
    for lane in vector {
        for scalar in transmute([VECTOR_LANES]f32)lane {
            value := f64(scalar)
            norm += value*value
        }
    }
    if math.is_nan(norm) || math.is_inf(norm, 0) || norm < 1e-12 do return {}, false
    weight := f32(1/math.sqrt(norm))
    scale := Vector_Lane{weight, weight, weight, weight}
    for &lane in vector do lane *= scale
    return vector, true
}
