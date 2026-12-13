// A path parameter captures a single segment and keeps percent encoding.
return function(app) {
    app.get(
        "/hello/:name",
        { public = true },
        function(req) {
            return "Hello, " + req.params.name + "!\n"
        }
    )
}
