return function(app) {
    app.get("/", {public=true}, @(req) "Hello from Squeeze! Try /hello/Sam\n")
    app.get("/hello/:name", {public=true}, @(req) "Hello, "+req.params.name+"!\n")
}
