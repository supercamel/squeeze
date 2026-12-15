// One loopback listener, one async SQLite worker, no external services.
local GLib = import("GLib")
local S = import("squeeze.nut"), sql = import("sqsql.nut")
local mount = import("routes.nut"), store = import("store.nut")
local demo = false
foreach (arg in vargv) {
    if (arg != "--demo") throw "Usage  sqgi main.nut [--demo]"
    demo = true
}

local options = {driver = "sqlite", timeout = 2}
local app = S.DevelopmentServer({connections = 32, handlers = 16, bodyBytes = 16384,
    responseBytes = 2097152}).allow_loopback()
// Keep the key out of worker environments and top-level error diagnostics.
local function configureAccess() {
    local key = GLib.getenv("PATCHBAY_KEY")
    GLib.unsetenv("PATCHBAY_KEY")
    if (demo) return true
    if (!key || key.len() < 16 || key.len() > 128 || regexp("[^!-~]").search(key)) return false
    app.authenticate(function(view) {
        if (view.headers.get("authorization", "") == "Bearer " + key) return {id = "owner"}
        return null
    })
    return true
}
if (!configureAccess())
    throw "Set PATCHBAY_KEY to 16–128 visible ASCII characters without spaces, or use --demo."
if (!demo) {
    local dir = GLib.getenv("PATCHBAY_DATA_DIR")
    if (!dir) dir = GLib.build_filenamev([GLib.get_user_data_dir(), "patchbay"])
    if (GLib.mkdir_with_parents(dir, 448) != 0) throw "Cannot open the Patchbay data directory"
    options.database <- GLib.build_filenamev([dir, "issues.db"])
}

// Only wait during startup and shutdown. Handlers await tasks on Squeeze's loop.
local function waitFor(task) {
    local loop = GLib.MainLoop.new(null, false), failure = null, result = null
    task.then(function(value) { result = value; loop.quit() },
              function(error) { failure = error; loop.quit() })
    loop.run()
    if (failure != null) throw failure
    return result
}

local dir = import("system").paths.script_dir
local read = {public = true, bodyBytes = 0}
foreach (name, mime in {["index.html"] = "text/html; charset=utf-8",
                         ["board.css"] = "text/css", ["board.js"] = "text/javascript"}) {
    local content = GLib.file_get_contents(GLib.build_filenamev([dir, "public", name]))
    app.get(name == "index.html" ? "/" : "/" + name, read, S.asset(content, mime))
}

local interrupted = false
local db = waitFor(sql.connectAsync(options))
try {
    waitFor(store.initialize(db, demo))
    mount(app, db, demo)
    local port = app.listen(0)
    if (GLib.DIR_SEPARATOR_S == "/") {
        foreach (sig in [2, 15]) GLib.unix_signal_add(0, sig, function() {
            interrupted = true
            app.stop()
            return true
        })
    }
    print("Patchbay " + (demo ? "demo" : "private") + "  http://127.0.0.1:" + port + "\n")
    stdout.flush()
    app.run()
} catch (e) {
    try { waitFor(db.close()) } catch (_) {}
    throw e
}
// A terminal interrupt can reach the worker before the server closes it.
try { waitFor(db.close()) } catch (e) { if (!interrupted) throw e }
