#+build !windows
package session

import "core:time"

local_clock :: proc() -> (now, zone: string) {
    now, _ = time.time_to_rfc3339(time.now(), include_nanos=false)
    return now, "UTC"
}
