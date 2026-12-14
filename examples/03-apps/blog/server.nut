// One deliberately public demo account, one active session, no database.
local GLib = import("GLib"), Gio = import("Gio")
local dir = GLib.path_get_dirname(__FILE__)
local S = import(dir + "/../../../squeeze.nut")
local app = S.DevelopmentServer().allow_loopback()

// Read an OS-generated key once at startup. Windows PowerShell exposes the
// system random number generator through .NET.
local newKey = function() {
    if (GLib.DIR_SEPARATOR_S == "\\") {
        local shell = GLib.getenv("SystemRoot") + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
        local launcher = Gio.SubprocessLauncher.new(Gio.SubprocessFlags.stdout_pipe)
        local child = launcher.spawnv([shell, "-NoProfile", "-NonInteractive", "-Command",
            "$b = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b); [Convert]::ToBase64String($b)"])
        launcher.close()
        local key = strip(child.communicate_utf8(null, null)[0])
        if (!child.get_successful() || key.len() != 44) throw "Cannot generate a session key"
        return GLib.Bytes.new(key)
    }
    local source = Gio.File.new_for_path("/dev/urandom").read(null)
    local key = source.read_bytes(32, null)
    source.close(null)
    if (key.get_size() != 32) throw "Cannot generate a session key"
    return key
}

local key = newKey(), serial = 0, session = null
local lifetime = 15 * 60
// Plain HTTP is only for this loopback demo. HttpOnly remains enabled.
local cookie = { secure = false, sameSite = "Strict", maxAge = lifetime }
local cookieName = "switchback"

local identify = function(view) {
    if (!session || GLib.get_monotonic_time() >= session.expires || !("cookie" in view.headers))
        return null
    foreach (pair in split(view.headers.cookie, ";")) {
        if (strip(pair) == cookieName + "=" + session.token)
            return { id = "reader" }
    }
    return null
}
app.authenticate(identify)

local read = { public = true, bodyBytes = 0 }
local html = "text/html; charset=utf-8"
local login = GLib.file_get_contents(dir + "/index.html")
local journal = GLib.file_get_contents(dir + "/journal.html")
app.get("/", read, function(req, res) {
    if (identify(req)) return res.status(303).header("Location", "/journal")
    res.bytes(login, html)
})
foreach (name, mime in { ["blog.css"] = "text/css", ["blog.js"] = "text/javascript",
                          ["ridge.svg"] = "image/svg+xml" }) {
    app.get("/" + name, read, S.asset(GLib.file_get_contents(dir + "/" + name), mime, true))
}

app.rate_limit("POST", "/login", { rate = 1, burst = 5 })
app.post("/login", {
    public = true, bodyBytes = 512,
    input = { username = "string", password = "string" }
}, function(req, res) {
    local data = req.json()
    if (data.username != "reader" || data.password != "trailhead")
        return res.status(403)

    // Every successful sign-in replaces the previous session.
    local token = GLib.compute_hmac_for_bytes(GLib.ChecksumType.sha256, key,
                                               GLib.Bytes.new((++serial).tostring()))
    session = { token = token, expires = GLib.get_monotonic_time() + lifetime * 1000000 }
    res.cookie(cookieName, token, cookie).status(204)
})

// The posts are only served through this authenticated route.
local members = { authenticated = true, bodyBytes = 0 }
app.get("/journal", members, function(req, res) {
    res.bytes(journal, html)
})
app.post("/logout", members, function(req, res) {
    session = null
    res.clear_cookie(cookieName, cookie).status(204)
})

local port = app.listen(vargv.len() ? vargv[0].tointeger() : 8080)
cookieName += "_" + port
print("Listening on http://127.0.0.1:" + port + "\n")
stdout.flush()
app.run()
