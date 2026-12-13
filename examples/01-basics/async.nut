// While one request waits, the same process can answer the other route.
return function(app) {
    app.get(
        "/slow",
        { public = true, handlerMs = 2000 },
        async function(req, res) {
            await sqgi.sleep(500)
            if (!req.cancelled) res.text("Finished waiting.\n")
        }
    )

    app.get("/fast", { public = true }, @(req) "Right away.\n")
}
