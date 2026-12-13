local GLib = import("GLib")
local dir = GLib.path_get_dirname(__FILE__)
local S = import(dir + "/../../squeeze.nut")

if (vargv.len() > 3 ||(vargv.len() == 3 && vargv[2] != "portable"))
    throw "usage: applications.nut [newsPort [statusPort [portable]]]"

local apps = S.Applications()

local news = apps.add(
    "news",
    {
        production = vargv.len() != 3,
        port = vargv.len() ? vargv[0].tointeger(): 8080,
        script = dir + "/apps/news.nut",
        sha256 = "75895f55c6615ea8283251a502d9b7f275356fb374a7bb0adc0309cdd7af3ac1",
        files = { bulletin = { path = dir + "/apps/bulletin.txt", maxBytes = 4096 } },
        pool = { workers = 1 }
    }
)

local status = apps.add(
    "status",
    {
        production = vargv.len() != 3,
        port = vargv.len() > 1 ? vargv[1].tointeger(): 8081,
        script = dir + "/apps/status.nut",
        sha256 = "7dd1536d96f85b2e5c6a7bf87816df255e58171d4d9e17224e9a33d131de2a47",
        settings = { label = "Operations" },
        pool = { workers = 1 }
    }
)

print("News on 127.0.0.1 port " + news + "\nStatus on 127.0.0.1 port " + status + "\n")
stdout.flush()
apps.run()
