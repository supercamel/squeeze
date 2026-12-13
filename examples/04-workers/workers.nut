local GLib = import("GLib")
local S = import(GLib.path_get_dirname(__FILE__) + "/../../squeeze.nut")

if (S.isWorker()) {
    local app = S.StandaloneServer().allow_loopback()
    app.get(
        "/",
        { public = true, bodyBytes = 0 },
        function(req, res) {
            res.text("hello from a Squeeze worker\n")
        }
    )

    // No pathname lookup after the worker enters its sandbox.
    local message = app.open_file(GLib.path_get_dirname(__FILE__) + "/worker-message.txt", 4096)
    app.get(
        "/message",
        { public = true, bodyBytes = 0 },
        async function(req, res) {
            local text = await message.read()
            res.text(text)
        }
    )

    S.worker(app)
} else {
    if (vargv.len() > 2) throw "usage: workers.nut [port [read-only|preloaded]]"

    local opts = { workers = 2 }
    if (vargv.len() > 1) opts.linuxSandbox <- vargv[1]

    local pool = S.Supervisor(__FILE__, opts)
    print(
        "Listening on 127.0.0.1 port " +
            pool.listen(vargv.len() ? vargv[0].tointeger(): 8080) + "\n"
    )
    stdout.flush()
    pool.run()
}
