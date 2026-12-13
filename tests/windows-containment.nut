// Run once as a desktop process and again inside an AppContainer.
local GLib=import("GLib"), win=import("SqWin","1.0")
local dir=GLib.path_get_dirname(__FILE__)
local S=import(dir+"/../squeeze.nut")
local isolated=vargv.len()==1 && vargv[0]=="contained"
if (win.is_app_container()!=isolated) throw "unexpected Windows process isolation"
local apps=S.Applications()
local spec={script=dir+"/../examples/apps/strict.nut",
    sha256=GLib.compute_checksum_for_bytes(GLib.ChecksumType.sha256,
        GLib.Bytes.new(GLib.file_get_contents(dir+"/../examples/apps/strict.nut"))),
    files={bulletin={path=dir+"/../examples/apps/bulletin.txt",stream=true,maxBytes=4096}},
    pool={workers=1}}
if (!isolated) {
    local refused=false
    try {apps.add("test",spec)}
    catch (e) {refused=e=="production requires a Windows AppContainer"}
    if (!refused || apps.pools.len()) throw "desktop production must refuse before binding"
    print("PASS desktop production refused before binding\n")
    return
}
apps.add("test",spec)
local ready=false
sqgi.timeout_add(100,function() {
    ready=apps.ready()
    if (!ready && !apps.status("test").quarantined) return true
    apps.stop()
    return false
})
sqgi.timeout_add(30000,function(){apps.stop();return false})
apps.run()
if (!ready) throw "isolated worker was never ready"
print("PASS isolated worker ready\n")
