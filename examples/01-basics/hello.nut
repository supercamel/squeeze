return function(app) {
    app.get("/", { public = true }, @(req) "Hello, world!\n")
}
