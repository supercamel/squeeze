// Echo text and binary messages. The browser must supply a same-origin handshake.
return function(app) {
    app.get("/", { public = true }, @(req) "Connect a WebSocket to /echo from this tab.\n")

    app.websocket(
        "/echo",
        { public = true },
        async function(ws, req) {
            await ws.send("Ready")
            while (true) {
                local message = await ws.receive()
                if (message == null) return
                await ws.send(message.data, message.binary)
            }
        }
    )
}
