// Load relative to the library, independent of the caller's working directory.
local GLib = import("GLib")
local root = GLib.path_get_dirname(__FILE__) + "/src/"
// Android asset compilation uses a logical source name. Resolve it
// against the runtime actually installed by the application wrapper.
local android = GLib.getenv("SQGI_ANDROID_RUNTIME")
if (android && __FILE__=="share/sqgi/squeeze/squeeze.nut")
    root = android + "/share/sqgi/squeeze/src/"
else if (android && GLib.getenv("SQGI_APP_SHARE"))
    root = GLib.getenv("SQGI_APP_SHARE") + "/squeeze/src/"
local S = {}
foreach (name in ["http", "content", "stream", "websocket", "mux", "ratelimit", "security", "json", "schema", "access", "routes", "groups", "audit", "admission", "server", "workers", "applications"])
    import(root + name + ".nut")(S)
return S
