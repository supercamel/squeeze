// Load relative to the library, independent of the caller's working directory.
local GLib = import("GLib")
local dir = import("system").paths.get("script_dir", null)
if (!dir) {
    // Older runtimes expose only the bytecode's logical source name.
    local share = GLib.getenv("SQGI_APP_SHARE")
    local android = GLib.getenv("SQGI_ANDROID_RUNTIME")
    if (android && __FILE__=="share/sqgi/squeeze/squeeze.nut")
        dir = android + "/share/sqgi/squeeze"
    else if (share && (android || __FILE__=="squeeze/squeeze.nut"))
        dir = share + "/squeeze"
    else dir = GLib.path_get_dirname(__FILE__)
}
local root = dir + "/src/"
return import(root+"modules.nut")(root)
