package main

import "provider"
import "core:encoding/json"
import "core:os"
import "core:testing"

@(test)
model_settings_round_trip :: proc(t: ^testing.T) {
    directory, error := os.make_directory_temp("", "conversation-settings-*", context.allocator)
    assert(error == nil)
    defer delete(directory)
    defer os.remove_all(directory)
    host := Host{directory=directory, model="offline-test", memory_model="offline-test-secondary"}
    assert(initialize_preferences(&host) == "")
    defer close_preferences(&host)
    fixture: []provider.Model
    when !#config(CONVERSATION_OFFLINE_TEST, false) {
        fixture = make([]provider.Model, 3, context.temp_allocator)
        fixture[0] = {"offline-test", "Primary", []string{"low", "high"}, true}
        fixture[1] = {"offline-test-secondary", "Secondary", []string{"low", "high"}, true}
        fixture[2] = {"offline-test-standard", "Standard", []string{}, false}
    }
    host.preferences.catalog = fixture
    defer host.preferences.catalog = nil
    when !#config(CONVERSATION_OFFLINE_TEST, false) {
        host.preferences.agy_catalog = OFFLINE_AGY_MODELS[:]
    }
    defer host.preferences.agy_catalog = nil

    data, read_err := preferences_read(&host, false)
    defer delete(data)
    testing.expect(t, read_err == "")
    object: json.Object
    assert(json.unmarshal_string(data, &object, .JSON, context.temp_allocator) == nil)
    revision, _ := object["revision"].(string)
    reply_model, _ := object["reply_model"].(string)
    memory_model, _ := object["memory_model"].(string)
    models, _ := object["models"].(json.Array)
    testing.expect(t, revision == "" && reply_model == "offline-test" && memory_model == "offline-test-secondary" && len(models) == 3)
    assert(len(models) == 3)
    standard, standard_ok := models[2].(json.Object)
    efforts, efforts_ok := standard["efforts"].(json.Array)
    testing.expect(t, standard_ok && efforts_ok && len(efforts) == 0)

    before := request_preference(&host, false)
    change := `{"revision":"","reply_model":"offline-test","reply_effort":"high","reply_fast":true,"memory_model":"offline-test","memory_effort":"low","memory_fast":false}`
    saved, save_err := preferences_save(&host, change)
    defer delete(saved)
    testing.expect(t, save_err == "")
    reply, memory := request_preference(&host, false), request_preference(&host, true)
    testing.expect(t, before == Model_Preference{"offline-test", "", false})
    testing.expect(t, reply == Model_Preference{"offline-test", "high", true})
    testing.expect(t, memory == Model_Preference{"offline-test", "low", false})
    _, conflict_err := preferences_save(&host, change)
    testing.expect(t, conflict_err == SETTINGS_CONFLICT)
    _, missing_err := preferences_save(&host, `{"revision":"1","reply_model":"offline-test","reply_effort":"high","memory_model":"offline-test","memory_effort":"low","memory_fast":false}`)
    testing.expect(t, missing_err == SETTINGS_INVALID)
    _, unsupported_err := preferences_save(&host, `{"revision":"1","reply_model":"offline-test-standard","reply_effort":"","reply_fast":true,"memory_model":"offline-test","memory_effort":"low","memory_fast":false}`)
    testing.expect(t, unsupported_err != "")
    invalid_revision := preferences_revision(&host)
    defer delete(invalid_revision)
    testing.expect(t, invalid_revision == "1")

    restarted := Host{directory=directory, model="other-reply", memory_model="other-memory"}
    assert(initialize_preferences(&restarted) == "")
    defer close_preferences(&restarted)
    testing.expect(t, request_preference(&restarted, false) == reply && request_preference(&restarted, true) == memory)
    revision_after_restart := preferences_revision(&restarted)
    defer delete(revision_after_restart)
    testing.expect(t, revision_after_restart == "1")

    agy_change := `{"revision":"1","reply_model":"agy:test-low","reply_effort":"","reply_fast":false,"memory_model":"offline-test","memory_effort":"low","memory_fast":false}`
    agy_result, agy_error := preferences_save(&host, agy_change)
    defer delete(agy_result)
    assert(agy_error == "" && json.unmarshal_string(agy_result, &object, .JSON, context.temp_allocator) == nil)
    agy_models, _ := object["antigravity_models"].(json.Array)
    assert(len(agy_models) == 1)
    model, _ := agy_models[0].(json.Object)
    agy_efforts, valid := model["efforts"].(json.Array)
    testing.expect(t, valid && len(agy_efforts) == 0 && request_preference(&host, false).model == "agy:test-low")
    _, agy_memory_error := preferences_save(&host, `{"revision":"2","reply_model":"offline-test","reply_effort":"","reply_fast":false,"memory_model":"agy:test-low","memory_effort":"","memory_fast":false}`)
    testing.expect(t, agy_memory_error == SETTINGS_INVALID)
}

@(test)
model_settings_before_sign_in :: proc(t: ^testing.T) {
    directory, err := os.make_directory_temp("", "conversation-settings-empty-*", context.allocator)
    assert(err == nil)
    defer delete(directory)
    defer os.remove_all(directory)
    host := Host{directory=directory}
    assert(initialize_preferences(&host) == "")
    defer close_preferences(&host)
    data, read_err := preferences_read(&host, false)
    defer delete(data)
    object: json.Object
    assert(read_err == "" && json.unmarshal_string(data, &object, .JSON, context.temp_allocator) == nil)
    revision, _ := object["revision"].(string)
    reply, _ := object["reply_model"].(string)
    models, present := object["models"].(json.Array)
    testing.expect(t, revision == "" && present)
    when #config(CONVERSATION_OFFLINE_TEST, false) {
        testing.expect(t, reply == "offline-test" && len(models) == 3)
    } else {
        testing.expect(t, reply == "" && len(models) == 0)
    }
}
