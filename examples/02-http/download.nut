// Run with "squeeze run". The only file is selected at startup.
// Managed workers get preopened files from their supervisor instead.
local GLib = import("GLib")
local path = GLib.path_get_dirname(__FILE__) + "/menu.csv"

return function(app) {
    local limit = 4096
    local download = app.open_download(path, limit)
    app.get("/menu.csv", { public = true, downloadBytes = limit }, download)
}
