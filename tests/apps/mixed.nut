// Supervise two different listeners and a module that fails to register.
local GLib=import("GLib")
local dir=GLib.path_get_dirname(__FILE__)
local S=import(dir+"/../../squeeze.nut")
local apps=S.Applications()
local news=apps.add("news",{
    script=dir+"/../../examples/04-workers/apps/news.nut",
    sha256="75895f55c6615ea8283251a502d9b7f275356fb374a7bb0adc0309cdd7af3ac1",pool={workers=1},
    files={bulletin={path=dir+"/a.txt",maxBytes=32}}
})
local status=apps.add("status",{
    script=dir+"/../../examples/04-workers/apps/status.nut",
    sha256="7dd1536d96f85b2e5c6a7bf87816df255e58171d4d9e17224e9a33d131de2a47",pool={workers=1},
    settings={label="Private status"},
    tls={certificate=vargv[0],private_key=vargv[0]+".key",minTls="1.3"}
})
apps.add("unavailable",{script=dir+"/unavailable.nut",
    sha256="1cd7a9434ca58507a3f98e4e6884ab7e801f56b04bbcdd4b7ed4e0033580fbae",pool={workers=1},
    settings={message="private-test-diagnostic"}})
sqgi.timeout_add(25,function() {
    if (!apps.status("news").ready || !apps.status("status").ready ||
        !apps.status("unavailable").restarts) return true
    if (apps.ready() || apps.status("unavailable").ready) throw "inconsistent readiness"
    print(news+" "+status+"\n")
    stdout.flush()
    return false
})
apps.run()
