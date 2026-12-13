return function(app, settings, files) {
    app.allow_loopback()

    app.get(
        "/",
        { public = true, bodyBytes = 0 },
        async function(req, res) {
            local bulletin = await files.bulletin.read()
            res.text(bulletin)
        }
    )
}
