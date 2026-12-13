return function(app, settings, files) {
    app.allow_loopback()

    app.get(
        "/",
        {
            public = true,
            bodyBytes = 0,
            output = { type = "object", fields = { service = "string", available = "bool" } }
        },
        function(req, res) {
            res.json({ service = settings.label, available = true })
        }
    )
}
