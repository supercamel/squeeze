local GLib=import("GLib")
local dir=GLib.path_get_dirname(__FILE__)
local S=import(dir+"/../../squeeze.nut")
if (vargv.len()>3 || (vargv.len()==3 && vargv[2]!="portable"))
    throw "usage: applications.nut [newsPort [statusPort [portable]]]"
local apps=S.Applications()
local news=apps.add("news",{
    production=vargv.len()!=3,
    port=vargv.len()?vargv[0].tointeger():8080,
    script=dir+"/apps/news.nut",
    sha256="04c572e374bbf6da630583f39cd2f912fed29dd46d90338f680beec619c280be",
    files={bulletin={path=dir+"/apps/bulletin.txt",maxBytes=4096}},
    pool={workers=1}
})
local status=apps.add("status",{
    production=vargv.len()!=3,
    port=vargv.len()>1?vargv[1].tointeger():8081,
    script=dir+"/apps/status.nut",
    sha256="dd770f6ac86a751c619523a78dc35d7687c2dbfd6c8fdbdf89cd40e826362c1c",
    settings={label="Operations"},
    pool={workers=1}
})
print("News on 127.0.0.1 port "+news+"\nStatus on 127.0.0.1 port "+status+"\n")
stdout.flush()
apps.run()
