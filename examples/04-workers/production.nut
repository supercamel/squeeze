local GLib = import("GLib")
local dir = GLib.path_get_dirname(__FILE__)
local S = import(dir + "/../../squeeze.nut")

local apps = S.Applications()

// Pin the reviewed module at release time. Update only after reviewing changes.
apps.add(
    "demo",
    {
        script = dir + "/apps/strict.nut",
        sha256 = "153a04c859690058537756adbcce790dcbaa270383a69ba8d5f2026b90820f99",
        files = {
            bulletin = { path = dir + "/apps/bulletin.txt", maxBytes = 4096, stream = true }
        },
        port = 8082,
        pool = { workers = 2 },
        budget = { handlers = 16, connections = 64 }
    }
)

local announced = false
sqgi.timeout_add(
    200,
    function() {
        local state = apps.status("demo")

        if (state.quarantined) {
            print("A demo worker has been paused after repeated failures. Check the deployment.\n")
            apps.stop()
            return false
        }

        if (state.ready && !announced) {
            print("Serving http://127.0.0.1:8082/health\n")
            stdout.flush()
            announced = true
        }

        return true
    }
)

apps.run()
