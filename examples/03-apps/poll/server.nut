// One process holds the vote counts and serves the three fixed browser assets.
local GLib = import("GLib")
local dir = GLib.path_get_dirname(__FILE__)
local S = import(dir + "/../../../squeeze.nut")

local app = S.DevelopmentServer().allow_loopback()
local read = { public = true, bodyBytes = 0 }

local asset = function(path, file, mime) {
    local data = GLib.file_get_contents(dir + "/" + file)
    app.get(path, read, S.asset(data, mime, true))
}

asset("/", "index.html", "text/html; charset=utf-8")
asset("/poll.css", "poll.css", "text/css")
asset("/poll.js", "poll.js", "text/javascript")

local drinks = [
    { name = "Blood orange", votes = 0 },
    { name = "Lime & mint", votes = 0 },
    { name = "Pink grapefruit", votes = 0 }
]
local total = 0
local results = {
    type = "array",
    max = drinks.len(),
    items = {
        type = "object",
        fields = { name = "string", votes = "integer" }
    }
}

app.get("/results", { public = true, bodyBytes = 0, output = results }, @(req) drinks)

app.rate_limit("POST", "/votes", { rate = 1, burst = 5 })
app.post(
    "/votes",
    {
        public = true,
        bodyBytes = 64,
        input = { choice = { type = "integer", min = 0, max = drinks.len() - 1 } },
        output = results
    },
    function(req, res) {
        if (total >= 10000)
            return res.status(409)

        ++ drinks[req.json().choice].votes
        ++ total
        res.json(drinks)
    }
)

local port = app.listen(vargv.len() ? vargv[0].tointeger(): 8080)
print("Listening on http://127.0.0.1:" + port + "\n")
stdout.flush()
app.run()
