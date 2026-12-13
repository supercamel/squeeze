local GLib = import("GLib")
local Squeeze = import(GLib.path_get_dirname(__FILE__) + "/../../squeeze.nut")

if (vargv.len() == 2 || vargv.len() > 4 ||(vargv.len() == 4 && ["h2", "h3"].find(vargv[3]) == null))
    throw "usage: server.nut [port [cert.pem key.pem [h2|h3]]]"

local app = Squeeze.StandaloneServer().allow_loopback()
local port = vargv.len() ? vargv[0].tointeger(): 8080
local tls = vargv.len() >= 3

local read = { public = true, bodyBytes = 0 }
app.get("/", read, function(req, res) { res.text("Hello from Squeeze!\n") })

app.get(
    "/users/:id",
    {
        public = true,
        bodyBytes = 0,
        output = { type = "object", fields = { id = "string" } }
    },
    function(req, res) {
        res.json({ id = req.params.id })
    }
)

local label = {
    type = "object",
    fields = { name = { type = "string", min = 1, max = 128 } }
}
app.rate_limit("POST", "/label", { rate = 5, burst = 10 })
app.post(
    "/label",
    {
        public = true,
        bodyBytes = 1024,
        handlerMs = 1000,
        input = label,
        output = label
    },
    function(req, res) {
        res.json(req.json())
    }
)

app.websocket(
    "/ws",
    async function(ws, req) {
        while (true) {
            local msg = await ws.receive()
            if (msg == null) break
            await ws.send(msg.data, msg.binary)
        }
    },
    { public = true }
)

local bound = tls ? app.listen_https(
    port,
    {
        certificate = vargv[1],
        private_key = vargv[2],
        http2 = vargv.len() == 4,
        http3 = vargv.len() == 4 && vargv[3] == "h3"
    }
): app.listen(port)

local standard = bound ==(tls ? 443: 80)
local origin =(tls ? "https": "http") + "://127.0.0.1" +(standard ? "": ":" + bound)

sqgi.timeout_add(
    1000,
    function() {
        foreach (event in app.security_events())
            print(event + "\n")

        return !app.stopping
    }
)

print("Listening on " + origin + "\n")
stdout.flush()
app.run()
