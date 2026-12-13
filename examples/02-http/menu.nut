// Use an explicit response when you need a status code or a header.
return function(app) {
    local menu = {
        lime = { name = "Lime soda", cents = 450, supplier = "Orchard" },
        orange = { name = "Orange juice", cents = 550, supplier = "Grove" }
    }

    app.get(
        "/drinks/:key",
        {
            public = true,
            output = { name = "string", cents = "integer" }
        },
        function(req, res) {
            local key = req.params.key
            if (!(key in menu))
                return res.status(404)

            // The response schema omits the internal supplier field.
            res.header("Cache-Control", "public, max-age=60").json(menu[key])
        }
    )
}
