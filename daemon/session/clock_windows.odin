package session

import "core:strings"
import win "core:sys/windows"
import "core:time"

foreign import kernel32 "system:kernel32.lib"

Dynamic_Time_Zone :: struct {
    information: win.TIME_ZONE_INFORMATION,
    key_name: [128]win.WCHAR,
    dynamic_daylight_disabled: win.BOOLEAN,
}

foreign kernel32 {
    GetDynamicTimeZoneInformation :: proc "system" (zone: ^Dynamic_Time_Zone) -> win.DWORD ---
}

local_clock :: proc() -> (now, zone: string) {
    info: Dynamic_Time_Zone
    status := GetDynamicTimeZoneInformation(&info)
    offset := 0
    zone = "UTC"
    if status != 0xffffffff {
        bias := info.information.Bias
        switch status {
        case 1: bias += info.information.StandardBias
        case 2: bias += info.information.DaylightBias
        }
        offset = -int(bias)
        label, _ := win.utf16_to_utf8(info.key_name[:], context.allocator)
        label = strings.trim_right_null(label)
        if label != "" do zone = label
    }
    local_time := time.time_add(time.now(), time.Duration(offset) * time.Minute)
    now, _ = time.time_to_rfc3339(local_time, offset, include_nanos=false)
    return
}
