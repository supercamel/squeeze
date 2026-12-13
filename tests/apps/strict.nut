// The supervisor receives filenames and trusted hashes from the test harness.
local GLib=import("GLib")
local S=import(GLib.path_get_dirname(__FILE__)+"/../../squeeze.nut")
local apps=S.Applications()
local port=apps.add("strict",{
    script=vargv[0],sha256=vargv[1],
    dependencies={[vargv[2]]=vargv[3]},
    files={asset={path=vargv[2],maxBytes=131072,stream=true}},
    limits={responseBytes=4096},
    secrets={fixture=vargv[4],unused=vargv[4]},
    upstreams={service={host="127.0.0.1",port=vargv[5].tointeger()}},
    pool={workers=1,backoffMs=50,quarantineAfter=2,quarantineMs=60000},
    budget={handlers=3}
})
local reported=false
sqgi.timeout_add(30,function() {
    local state=apps.status("strict")
    if (state.ready && !reported) {
        reported=true
        print(port+" "+apps.pools.strict.slots[0].child.get_identifier()+"\n")
        stdout.flush()
    }
    if (state.quarantined) {
        print("paused "+state.restarts+"\n")
        stdout.flush()
        return false
    }
    return true
})
apps.run()
