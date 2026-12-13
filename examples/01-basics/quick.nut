// Use the same registration module for local runs and managed workers.
return function(app) {
    app.get("/", { public = true }, @(req) "Hello from Squeeze!\n")

    local api = app.group("/api", { public = true, handlerMs = 1000 })
    api.get(
        "/hello/:name",
        { output = { hello = "string" } },
        @(req) { hello = req.params.name }
    )

    api.post(
        "/sum",
        {
            bodyBytes = 256,
            input = { a = "integer", b = "integer" },
            output = { sum = "integer" }
        },
        function(req) {
            local data = req.json()
            return { sum = data.a + data.b }
        }
    )
}
