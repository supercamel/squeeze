// The application owns the GLib main loop. Expose only a fixed, public
// response because other apps on this device can connect to loopback.
local GLib = import("GLib")
local runtime = GLib.getenv("SQGI_ANDROID_RUNTIME")
if (!runtime) throw "missing Android runtime"
local S = import(runtime + "/share/sqgi/squeeze/squeeze.nut")

return function() {
    local app = S.StandaloneServer(
        {
            connections = 8,
            handlers = 4,
            bodyBytes = 1024,
            responseBytes = 4096,
            idleMs = 5000,
            handlerMs = 1000,
            shutdownMs = 1000
        }
    ).allow_loopback()

    app.get(
        "/",
        { public = true, bodyBytes = 0 },
        function(req, res) {
            res.text("Squeeze is running on this device.\n")
        }
    )

    app.get(
        "/health",
        {
            public = true,
            bodyBytes = 0,
            output = {
                type = "object",
                fields = { available = "bool", service = "string" }
            }
        },
        function(req, res) {
            res.json({ available = true, service = "Squeeze" })
        }
    )

    local port = app.listen(0, "127.0.0.1")
    return { server = app, url = "http://127.0.0.1:" + port }
}
