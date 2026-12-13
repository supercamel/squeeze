// Run once as a desktop process and again inside an AppContainer.
local GLib=import("GLib"), win=import("SqWin","1.0")
local dir=GLib.path_get_dirname(__FILE__)
local S=import(dir+"/../squeeze.nut")
local isolated=vargv.len()==1 && vargv[0]=="contained"
if (win.is_app_container()!=isolated) throw "unexpected Windows process isolation"
local apps=S.Applications()
local spec={script=dir+"/../examples/04-workers/apps/strict.nut",
    sha256=GLib.compute_checksum_for_bytes(GLib.ChecksumType.sha256,
        GLib.Bytes.new(GLib.file_get_contents(dir+"/../examples/04-workers/apps/strict.nut"))),
    files={bulletin={path=dir+"/../examples/04-workers/apps/bulletin.txt",stream=true,maxBytes=4096}},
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
// If the isolated test fails, repeat the startup handshake once with the
// public fixture and report the failed operation. Production workers keep
// stderr suppressed and never share these diagnostics.
local diagnose=function(pool) {
    local stage="launch", child=null
    try {
        local Gio=import("Gio"), flags=Gio.SubprocessFlags
        local launcher=Gio.SubprocessLauncher.new(flags.stdin_pipe|flags.stdout_pipe|flags.stderr_merge)
        launcher.set_environ(pool.environment)
        child=launcher.spawnv(pool.command())
        stage="share listener"
        local transfer=win.duplicate(pool.socket,child.get_identifier().tointeger(),1024,600)
        stage="write configuration"
        local pipe=child.get_stdin_pipe()
        pipe.write_bytes(transfer,null)
        pipe.write_bytes(pool.startup,null)
        pipe.close(null)
        stage="read initialization"
        local bytes=child.get_stdout_pipe().read_bytes(2048,null)
        if (bytes.get_size()) print("Fixture worker: "+bytes.get_data()+"\n")
        else {
            child.wait(null)
            print("Fixture worker exited with "+child.get_exit_status()+"\n")
        }
    } catch (e) {
        print("Fixture failure at "+stage+" "+(e instanceof sqgi.GError?e.message:e)+"\n")
    }
    stdout.flush()
}
local ready=false
sqgi.timeout_add(100,function() {
    ready=apps.ready()
    if (!ready && !apps.status("test").quarantined) return true
    if (!ready) {
        local pool=apps.pools.test
        print("Fixture launched "+(pool.slots[0].started!=0)+" times restarted "+pool.restarts+"\n")
        diagnose(pool)
    }
    apps.stop()
    return false
})
sqgi.timeout_add(30000,function(){apps.stop();return false})
apps.run()
if (!ready) throw "isolated worker was never ready"
print("PASS isolated worker ready\n")
