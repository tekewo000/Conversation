package main

import "session"
import "core:strings"
import "core:time"

// Only selected at compile time by the dedicated offline integration build.
offline_request :: proc(instructions, input_json: string, on_delta: session.Emit, data: rawptr) -> (string, string) {
    if instructions == "" || input_json == "" do return "", "Missing input."
    if (cast(^Call)data).memory {
        time.sleep(350*time.Millisecond)
        if strings.contains(input_json, "weather-preference") do return strings.clone(`{"memories":[]}`), ""
        return strings.clone(`{"memories":[{"kind":"fact","subject":"user","key":"weather-preference","text":"雨が強い日は外出を控えて家で過ごすのが好きです。","scope":"real","certainty":"explicit","source_ids":[1]}],"continuity_delta":{"threads":[{"key":"weather","text":"休日の過ごし方","status":"active","source_ids":[1]}]}}`), ""
    }
    if strings.contains(input_json, "土砂降り") && !strings.contains(input_json, "weather-preference") {
        return "", "Semantic memory did not reach the reply prompt."
    }
    if on_delta == nil do return "", "No stream callback."
    if !(cast(^Call)data).retry && strings.contains(input_json, "offline-interrupt") {
        return "", "Simulated interrupted reply."
    }
    time.sleep(180*time.Millisecond)
    on_delta("そうだね。", data)
    on_delta("覚えておくよ。\n<assi", data)
    on_delta("stant_state>\n", data)
    return strings.clone("そうだね。覚えておくよ。\n<assistant_state>\n"+`{"emotion":"嬉しい","event":"会話","reason":"教えてくれた","scope":"shared"}`), ""
}
