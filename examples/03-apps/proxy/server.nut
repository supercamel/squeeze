// Start backends.mjs first. Both public names share a TLS listener.
local GLib = import("GLib")
local dir = GLib.path_get_dirname(__FILE__)
local S = import(dir + "/../../../squeeze.nut")
if (vargv.len() < 2) throw "Usage: sqgi server.nut cert.pem key.pem [port]"

local proxy = S.ReverseProxy()
proxy.proxy_host("logs.example.com", "http://127.0.0.1:8081", { public = true })
proxy.proxy_host("cloud.example.com", "http://127.0.0.1:8082", { public = true })

local port = proxy.listen_https(vargv.len() > 2 ? vargv[2].tointeger() : 8443, {
    certificate = vargv[0],
    private_key = vargv[1]
})
print("Listening on https://127.0.0.1:" + port + "\n")
stdout.flush()
proxy.run()
