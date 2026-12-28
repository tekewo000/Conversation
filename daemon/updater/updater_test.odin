#+build windows
package updater

import "core:c"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import win "core:sys/windows"
import "core:testing"
import "core:time"

@(test)
signed_manifest :: proc(t: ^testing.T) {
    // A fixed fixture signed with a disposable .NET ECDsaCng P-256 test key.
    manifest := `{"schema":1,"version":"0.12.4","channel":"win","package_id":"ConversationDesktop","file_name":"ConversationDesktop-0.12.4-full.nupkg","size":42,"sha256":"0000000000000000000000000000000000000000000000000000000000000000"}`
    signature_hex := "d2a697ec4e41e528d6752b167655b9abc2658ce532c3c81ed74fc5198527d510977d48e1bf6ba431e66b0c5376a33399a34acd5ecc082181c8c8dbd281760182"
    public_hex := "9b2da7a0d580a4804e5dfc0039d489c76f8b10c9b13789b0c08a10f8a1341aac1e5becf7e51b3af5309da67863c74387f235aafd5802a152fe70c02bffa11ace"
    key, valid_key := public_key(public_hex)
    signature, valid_sig := hex.decode(transmute([]byte)signature_hex, context.temp_allocator)
    assert(valid_key && valid_sig)
    body := transmute([]byte)manifest
    verified, err := verify_manifest(body, signature, key, "0.12.3", "0.12.4", 42)
    testing.expectf(t, err == "" && verified.version == "0.12.4" && verified.size == 42, "%s", err)
    _, wrong_size := verify_manifest(body, signature, key, "0.12.3", "0.12.4", 43)
    _, wrong_tag := verify_manifest(body, signature, key, "0.12.3", "0.12.5", 42)
    _, downgrade := verify_manifest(body, signature, key, "0.13.0", "0.12.4", 42)
    _, same := verify_manifest(body, signature, key, "0.12.4", "0.12.4", 42)
    _, changed := verify_manifest(body[:len(body)-1], signature, key, "0.12.3", "0.12.4", 42)
    _, short_sig := verify_manifest(body, signature[:len(signature)-1], key, "0.12.3", "0.12.4", 42)
    testing.expect(t, wrong_size != "" && wrong_tag != "" && downgrade != "" && same != "" && changed != "" && short_sig != "")
}

@(test)
release_filter :: proc(t: ^testing.T) {
    assets := [?]GitHub_Asset{
        {MANIFEST_NAME, asset_url("0.12.10", MANIFEST_NAME), "uploaded", 512},
        {SIGNATURE_NAME, asset_url("0.12.10", SIGNATURE_NAME), "uploaded", 64},
        {package_name("0.12.10"), asset_url("0.12.10", package_name("0.12.10")), "uploaded", 42},
    }
    release := GitHub_Release{tag_name="pc-v0.12.10", assets=assets[:]}
    found, size := stable_assets(release, "0.12.9")
    testing.expect(t, found == "0.12.10" && size == 42)
    release.tag_name = "v0.12.10"
    found, _ = stable_assets(release, "0.12.9")
    testing.expect(t, found == "")
    release.tag_name, release.prerelease = "pc-v0.12.10", true
    found, _ = stable_assets(release, "0.12.9")
    testing.expect(t, found == "")
    release.prerelease = false
    assets[2].browser_download_url = "https://github.com/wrong/repository/releases/download/pc-v0.12.10/ConversationDesktop-0.12.10-full.nupkg"
    found, _ = stable_assets(release, "0.12.9")
    testing.expect(t, found == "")
    testing.expect(t, !version_is_newer("0.12.010", "0.12.9") && !version_is_newer("0.12.10-rc1", "0.12.9"))
}

@(test)
redirect_policy :: proc(t: ^testing.T) {
    _, _, github := update_url(asset_url("0.12.10", SIGNATURE_NAME), false, true)
    _, _, cdn := update_url("https://release-assets.githubusercontent.com/blob?x=y", false, false)
    _, _, direct_cdn := update_url("https://release-assets.githubusercontent.com/blob?x=y", false, true)
    _, _, spoofed := update_url("https://release-assets.githubusercontent.com.evil.test/blob", false, false)
    _, _, insecure := update_url("http://release-assets.githubusercontent.com/blob", false, false)
    _, _, port := update_url("https://release-assets.githubusercontent.com:443/blob", false, false)
    _, _, userinfo := update_url("https://github.com@release-assets.githubusercontent.com/blob", false, false)
    _, _, no_api_redirect := update_url("https://api.github.com/repos/other/project/releases", true, false)
    testing.expect(t, github && cdn && !direct_cdn && !spoofed && !insecure && !port && !userinfo && !no_api_redirect)
}

@(test)
verified_package :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "conversation-pc-package-*", context.allocator)
    assert(err == nil)
    defer delete(dir)
    defer os.remove_all(dir)
    path := fmt.tprintf("%s\\update.nupkg", dir)
    assert(os.write_entire_file(path, "abc") == nil)
    offer := Offer{size=3, sha256="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}
    op := Operation{started=time.tick_now(), timeout=5*time.Second}
    verified, verify_err := open_staged_package(path, offer, op)
    testing.expectf(t, verify_err == "" && verified != win.INVALID_HANDLE_VALUE, "%s", verify_err)
    if verified != win.INVALID_HANDLE_VALUE do win.CloseHandle(verified)
    offer.sha256 = "0000000000000000000000000000000000000000000000000000000000000000"
    corrupt, corrupt_err := open_staged_package(path, offer, op)
    testing.expect(t, corrupt == win.INVALID_HANDLE_VALUE && corrupt_err != "")
    op.cancel = proc(_: rawptr) -> bool { return true }
    cancelled, cancel_err := open_staged_package(path, offer, op)
    testing.expect(t, cancelled == win.INVALID_HANDLE_VALUE && cancel_err == "Windows update cancelled.")
}

when #config(CONVERSATION_OFFLINE_TEST, false) {
    @(test)
    repair_corrupt_cache :: proc(t: ^testing.T) {
        root, temp_err := os.make_directory_temp("", "conversation-pc-repair-*", context.allocator)
        assert(temp_err == nil)
        defer delete(root)
        defer os.remove_all(root)
        packages := fmt.tprintf("%s\\packages", root)
        assert(os.mkdir(packages) == nil)
        fixture_env :: "CONVERSATION_PC_UPDATE_FIXTURE"
        previous, had_previous := os.lookup_env(fixture_env, context.temp_allocator)
        assert(os.set_env(fixture_env, root) == nil)
        defer if had_previous { os.set_env(fixture_env, previous) } else { os.unset_env(fixture_env) }
        offer := Offer{
            file_name=package_name("0.12.4"), size=3,
            sha256="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        }
        source := fmt.tprintf("%s\\%s", root, offer.file_name)
        cache := fmt.tprintf("%s\\%s", packages, offer.file_name)
        assert(os.write_entire_file(cache, "old") == nil)
        assert(os.write_entire_file(source, "bad") == nil)
        op := Operation{started=time.tick_now(), timeout=5*time.Second}
        failed, download_err := stage_package(packages, cache, offer, op)
        defer delete(failed)
        content, read_ok := read_local(cache, 3)
        testing.expect(t, failed == "" && download_err != "" && read_ok && string(content) == "old")
        assert(os.write_entire_file(source, "abc") == nil)
        verified, stage_err := stage_package(packages, cache, offer, op)
        defer delete(verified)
        content, read_ok = read_local(cache, 3)
        testing.expectf(t, verified == cache && stage_err == "" && read_ok && string(content) == "abc", "%s", stage_err)
        assert(os.remove(source) == nil)
        reused, reuse_err := stage_package(packages, cache, offer, op)
        defer delete(reused)
        testing.expect(t, reused == cache && reuse_err == "")
        assert(os.remove(cache) == nil && os.mkdir(cache) == nil)
        rejected, path_err := stage_package(packages, cache, offer, op)
        defer delete(rejected)
        testing.expect(t, rejected == "" && path_err != "" && safe_path(cache, true))
    }
}

@(test)
windows_argument_round_trip :: proc(t: ^testing.T) {
    args := [?]string{`C:\Program Files\Conversation\Update.exe`, "apply", "--", "--tray", `C:\保存先 foo\`, `inner "alpha"`, ""}
    command, ok := build_command(args[:])
    assert(ok)
    count: c.int
    values := win.CommandLineToArgvW(win.utf8_to_wstring(command), &count)
    assert(values != nil)
    defer win.LocalFree(rawptr(values))
    assert(count == len(args))
    for expected, i in args {
        actual, err := win.wstring_to_utf8(values[i], allocator=context.temp_allocator)
        testing.expectf(t, err == nil && expected == actual, "argument %d was %q, expected %q", i, actual, expected)
    }
}
