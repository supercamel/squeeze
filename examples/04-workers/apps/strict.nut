// Public loopback example. The supervisor selects the production profile.
return function(app, settings, files) {
    app.allow_hosts(["localhost:8082", "127.0.0.1:8082"])

    app.get(
        "/bulletin",
        { public = true, bodyBytes = 0, downloadBytes = 4096 },
        files.bulletin
    )

    app.get(
        "/health",
        {
            public = true,
            bodyBytes = 0,
            output = { type = "object", fields = { available = "bool" } }
        },
        function(req, res) {
            res.json({ available = true })
        }
    )

    local count = { type = "integer", min = 0, max = 1000 }
    app.post(
        "/sum",
        {
            public = true,
            bodyBytes = 128,
            input = { type = "object", fields = { a = count, b = count } },
            output = { type = "object", fields = { sum = "integer" } }
        },
        function(req, res) {
            local values = req.json()
            res.json({ sum = values.a + values.b })
        }
    )
}
