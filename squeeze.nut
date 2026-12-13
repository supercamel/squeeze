// Load relative to the library, independent of the caller's working directory.
local GLib = import("GLib")
local root = GLib.path_get_dirname(__FILE__) + "/src/"
local S = {}
foreach (name in ["http", "content", "stream", "websocket", "mux", "ratelimit", "security", "json", "schema", "access", "routes", "audit", "admission", "server", "workers", "applications"])
    import(root + name + ".nut")(S)
return S
