return function(root) {
    local S = {}
    foreach (name in ["http", "content", "files", "stream", "websocket", "mux", "ratelimit", "security", "json", "schema", "access", "routes", "groups", "audit", "admission", "server", "workers", "applications", "proxy-ws", "proxy"])
        import(root + name + ".nut")(S)
    return S
}
