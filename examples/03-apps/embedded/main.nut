// Run with sqgi from a folder outside the Squeeze checkout.
local GLib = import("GLib")
local S = import("squeeze.nut")
local loop = GLib.MainLoop.new(null, false)
local ticks = 0

local server = S.loopback()
server.get("/status", { public = true, output = { ticks = "integer" } }, @(req) { ticks = ticks })
local port = server.listen(0)
print("Listening on http://127.0.0.1:" + port + "/status\n")
stdout.flush()

// The application keeps its own event loop. GTK already provides one.
GLib.timeout_add(0, 1000, function() {
        ticks++
        return true
})
loop.run()
server.stop()
