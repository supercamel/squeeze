// Load relative to the library, independent of the caller's working directory.
local GLib = import("GLib")
local root = GLib.path_get_dirname(__FILE__) + "/src/"
// Packaged bytecode uses a logical source name. Resolve it
// against the runtime actually installed by the application wrapper.
local share = GLib.getenv("SQGI_APP_SHARE")
local android = GLib.getenv("SQGI_ANDROID_RUNTIME")
if (android && __FILE__=="share/sqgi/squeeze/squeeze.nut")
    root = android + "/share/sqgi/squeeze/src/"
else if (share && (android || __FILE__=="squeeze/squeeze.nut"))
    root = share + "/squeeze/src/"
return import(root+"modules.nut")(root)
