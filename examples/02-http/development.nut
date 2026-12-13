// Raw body and streaming demonstration on loopback.
local GLib = import("GLib")
local S = import(GLib.path_get_dirname(__FILE__) + "/../../squeeze.nut")
local app = S.DevelopmentServer().allow_loopback()

app.rate_limit("POST", "/echo", { rate = 5, burst = 10 })
app.post("/echo", { public = true }, function(req, res) { res.bytes(req.body) })

app.get(
    "/events",
    { public = true, bodyBytes = 0 },
    function(req, res) {
        res.stream(
            async function(write) {
                await write("data: ready\n\n")
                await sqgi.sleep(100)
                await write("data: done\n\n")
            },
            "text/event-stream"
        )
    }
)

local port = app.listen(vargv.len() ? vargv[0].tointeger(): 8081)
print("Listening on http://127.0.0.1:" + port + "\n")
stdout.flush()
app.run()
